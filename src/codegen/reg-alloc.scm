(define-library (codegen reg-alloc)
  (export collect-vars-from-insn
          analyze-liveness
          linear-scan-allocate
          allocate-spill-slots
          rewrite-lir
          calculate-frame-size-from-lir
          lower-symbolic-lir)
  (import (scheme base)
          (scheme write)
          (scheme cxr)
          (srfi 1))
  (begin
    ;; Local helper to remove duplicates
    (define (remove-duplicates lst)
      (cond
        ((null? lst) '())
        ((member (car lst) (cdr lst)) (remove-duplicates (cdr lst)))
        (else (cons (car lst) (remove-duplicates (cdr lst))))))

    ;; Extract all symbolic variables from a single LIR instruction
    (define (collect-vars-from-insn insn)
      (let ((vars '()))
        (letrec ((scan (lambda (x)
                         (cond
                           ((null? x) #f)
                           ((pair? x)
                            (cond
                              ((and (eq? (car x) 'var)
                                    (pair? (cdr x))
                                    (or (symbol? (cadr x)) (pair? (cadr x)))
                                    (pair? (cddr x)))
                               (set! vars (cons (cadr x) vars)))
                              (else
                               (scan (car x))
                               (scan (cdr x)))))))))
          (scan insn)
          (remove-duplicates vars))))

    ;; Quicksort helper to sort intervals by start index ascending
    (define (sort-intervals lst)
      (cond
        ((null? lst) '())
        (else
         (let ((pivot (car lst)))
           (append (sort-intervals (filter (lambda (x) (< (cadr x) (cadr pivot))) (cdr lst)))
                   (list pivot)
                   (sort-intervals (filter (lambda (x) (>= (cadr x) (cadr pivot))) (cdr lst))))))))

    ;; Extract all unique symbolic variables from LIR instructions
    (define (collect-vars instructions)
      (let ((vars '()))
        (letrec ((scan (lambda (x)
                         (cond
                           ((null? x) #f)
                           ((pair? x)
                            (cond
                              ((and (eq? (car x) 'var)
                                    (pair? (cdr x))
                                    (or (symbol? (cadr x)) (pair? (cadr x)))
                                    (pair? (cddr x)))
                               (set! vars (cons (cadr x) vars)))
                              (else
                               (scan (car x))
                               (scan (cdr x)))))))))
          (scan instructions)
          (remove-duplicates vars))))

    ;; Calculate the frame size from LIR instructions (max stack offset encountered)
    (define (calculate-frame-size-from-lir instructions init-si)
      (let ((max-offset 0))
        (letrec ((scan (lambda (x)
                         (cond
                           ((null? x) #f)
                           ((pair? x)
                            (cond
                              ((and (eq? (car x) 'offset) (pair? (cdr x)) (number? (cadr x)) (eq? (caddr x) '%rbp))
                               (let ((offset (cadr x)))
                                 (if (< offset 0)
                                     (set! max-offset (max max-offset (- 0 offset)))
                                     #f)))
                              (else
                               (scan (car x))
                               (scan (cdr x)))))))))
          (scan instructions)
          (let ((word-count (quotient max-offset 8)))
            (max word-count (quotient (- 0 init-si) 8))))))

    ;; Analyze liveness of a sequence of LIR instructions (filtered for local variables)
    (define (analyze-liveness instructions locals)
      (let ((intervals '()))
        (let loop ((insns instructions) (idx 0))
          (if (null? insns)
              (sort-intervals intervals)
              (let* ((insn (car insns))
                     (all-vars (collect-vars-from-insn insn))
                     (vars (filter (lambda (v) (member v locals)) all-vars)))
                (for-each (lambda (v)
                            (let ((existing (assoc v intervals)))
                              (if existing
                                  (set-car! (cddr existing) idx)
                                  (set! intervals (cons (list v idx idx) intervals)))))
                          vars)
                (loop (cdr insns) (+ idx 1)))))))

    ;; Linear Scan Register Allocator (with forced spilling of captured-vars)
    (define (linear-scan-allocate intervals captured-vars)
      (let ((available-regs '(%rbx %r12 %r13))
            (active '()) ; list of (var reg start end) sorted by end ascending
            (spills '()) ; list of (var start end)
            (allocations '())) ; list of (cons var reg)
        
        (define (expire-old-intervals start-idx)
          (let loop ()
            (if (not (null? active))
                (let* ((first-active (car active))
                       (act-var (car first-active))
                       (act-reg (cadr first-active))
                       (act-end (cadddr first-active)))
                  (if (< act-end start-idx)
                      (begin
                        (set! active (cdr active))
                        (set! available-regs (cons act-reg available-regs))
                        (loop))
                      #f))
                #f)))
                
        (define (add-active var reg start end)
          (letrec ((insert (lambda (lst)
                             (cond
                               ((null? lst) (list (list var reg start end)))
                               ((< end (cadddr (car lst)))
                                (cons (list var reg start end) lst))
                               (else
                                (cons (car lst) (insert (cdr lst))))))))
            (set! active (insert active))))
            
        (for-each (lambda (interval)
                    (let* ((v (car interval))
                           (start (cadr interval))
                           (end (caddr interval)))
                      ;; 1. Expire old intervals
                      (expire-old-intervals start)
                      
                      ;; 2. Allocate or Spill
                      (if (member v captured-vars)
                          ;; Forced spill for captured variables!
                          (set! spills (cons (list v start end) spills))
                          ;; Standard allocation
                          (if (not (null? available-regs))
                              (let ((reg (car available-regs)))
                                (set! available-regs (cdr available-regs))
                                (set! allocations (cons (cons v reg) allocations))
                                (add-active v reg start end))
                              (if (not (null? active))
                                  (let* ((longest-active (last active))
                                         (act-var (car longest-active))
                                         (act-reg (cadr longest-active))
                                         (act-start (caddr longest-active))
                                         (act-end (cadddr longest-active)))
                                    (if (> act-end end)
                                        (begin
                                          (set! active (remove (lambda (x) (eq? (car x) act-var)) active))
                                          (set! spills (cons (list act-var act-start act-end) spills))
                                          (set! allocations (remove (lambda (x) (eq? (car x) act-var)) allocations))
                                          
                                          (set! allocations (cons (cons v act-reg) allocations))
                                          (add-active v act-reg start end))
                                        (set! spills (cons (list v start end) spills))))
                                  (set! spills (cons (list v start end) spills)))))))
                  intervals)
        (list allocations spills)))

    ;; Relative Stack Slot Allocator with Reuse
    (define (allocate-spill-slots spills)
      (let ((sorted-spills (sort-intervals spills))
            (active-slots '()) ; list of (slot-word end-idx)
            (slot-allocations '())) ; list of (cons var slot-word)
        
        (define (expire-slots start-idx)
          (set! active-slots (remove (lambda (x) (< (cadr x) start-idx)) active-slots)))
          
        (define (find-available-slot)
          (let loop ((slot 1))
            (if (any (lambda (x) (= (car x) slot)) active-slots)
                (loop (+ slot 1))
                slot)))
                
        (for-each (lambda (spill)
                    (let* ((v (car spill))
                           (start (cadr spill))
                           (end (caddr spill)))
                      ;; 1. Expire slots
                      (expire-slots start)
                      ;; 2. Find smallest available slot
                      (let ((slot (find-available-slot)))
                        (set! active-slots (cons (list slot end) active-slots))
                        (set! slot-allocations (cons (cons v slot) slot-allocations)))))
                  sorted-spills)
        slot-allocations))

    ;; Rewrite LIR instructions (replace variables and patch frame sizes)
    (define (rewrite-lir instructions allocations slots parent-mappings global-mappings init-si boxed-diff total-diff boxed-slots)
      (letrec ((replace-val (lambda (x)
                              (cond
                                ((null? x) '())
                                ((pair? x)
                                 (cond
                                   ;; Case 1: (offset (var sym type) reg)
                                   ((and (eq? (car x) 'offset)
                                         (pair? (cdr x))
                                         (pair? (cadr x))
                                         (eq? (caadr x) 'var)
                                         (pair? (cdadr x))
                                         (or (symbol? (cadadr x)) (pair? (cadadr x)))
                                         (pair? (cddr x)))
                                    (let* ((sym (cadadr x))
                                           (reg (caddr x))
                                           (b-local-reg (assoc sym allocations))
                                           (b-local-slot (assoc sym slots))
                                           (b-parent (assoc sym parent-mappings))
                                           (b-global (assoc sym global-mappings)))
                                      (cond
                                        (b-local-reg
                                         (cdr b-local-reg))
                                        (b-local-slot
                                         (let ((offset (- init-si (* (cdr b-local-slot) 8))))
                                           (list 'offset offset reg)))
                                        (b-parent
                                         (list 'offset (cdr b-parent) reg))
                                        (b-global
                                         (list 'offset (cdr b-global) reg))
                                        (else x))))
                                   
                                   ;; Case 2: (var sym type)
                                   ((and (eq? (car x) 'var)
                                         (pair? (cdr x))
                                         (or (symbol? (cadr x)) (pair? (cadr x)))
                                         (pair? (cddr x)))
                                    (let* ((sym (cadr x))
                                           (b-local-reg (assoc sym allocations))
                                           (b-local-slot (assoc sym slots))
                                           (b-parent (assoc sym parent-mappings))
                                           (b-global (assoc sym global-mappings)))
                                      (cond
                                        (b-local-reg
                                         (cdr b-local-reg))
                                        (b-local-slot
                                         (let ((offset (- init-si (* (cdr b-local-slot) 8))))
                                           (list 'offset offset '%rbp)))
                                        (b-parent
                                         (let ((val (cdr b-parent)))
                                           (if (symbol? val)
                                               val
                                               (list 'offset val '%rbp))))
                                        (b-global
                                         (list 'offset (cdr b-global) '%rbp))
                                        (else x))))
                                   (else
                                    (cons (replace-val (car x)) (replace-val (cdr x))))))
                                 (else x)))))
        
        (append-map (lambda (insn)
               (cond
                 ((not (pair? insn)) (list insn))
                 ((eq? (car insn) 'subq)
                  (if (and (pair? (cdr insn)) (pair? (cadr insn)) (eq? (caadr insn) 'imm) (pair? (cddr insn)) (eq? (caddr insn) '%rsp))
                      (cons (list 'subq (list 'imm (+ (cadr (cadr insn)) (* total-diff 8))) '%rsp)
                            (map (lambda (b)
                                   (list 'movq (list 'imm 19) (list 'offset (- init-si (* (cdr b) 8)) '%rbp)))
                                 boxed-slots))
                      (list insn)))
                 ((eq? (car insn) 'safepoint)
                  (let ((label (cadr insn))
                        (local (caddr insn))
                        (frame (cadddr insn))
                        (arg (list-ref insn 4)))
                    (list (list 'safepoint label (+ local boxed-diff) (+ frame total-diff) arg))))
                 ((eq? (car insn) 'cooperative-gc-check)
                  (let ((label (cadr insn))
                        (local (caddr insn))
                        (frame (cadddr insn)))
                    (list (list 'cooperative-gc-check label (+ local boxed-diff) (+ frame total-diff)))))
                 ((eq? (car insn) 'c-call-with-label)
                  (let ((func (cadr insn))
                        (label (caddr insn))
                        (local (list-ref insn 3))
                        (frame (list-ref insn 4))
                        (arg (list-ref insn 5)))
                    (list (list 'c-call-with-label func label (+ local boxed-diff) (+ frame total-diff) arg))))
                 ((eq? (car insn) 'c-call-blocking)
                  (let ((func (cadr insn))
                        (label (caddr insn))
                        (local (list-ref insn 3))
                        (frame (list-ref insn 4))
                        (arg (list-ref insn 5)))
                    (list (list 'c-call-blocking func label (+ local boxed-diff) (+ frame total-diff) arg))))
                 ((eq? (car insn) 'box-flonum)
                  (let ((src (cadr insn))
                    (dest (caddr insn))
                    (label (cadddr insn))
                    (local (list-ref insn 4))
                    (frame (list-ref insn 5))
                    (arg (list-ref insn 6))
                    (asid (list-ref insn 7)))
                (list (list 'box-flonum src dest label (+ local boxed-diff) (+ frame total-diff) arg asid))))
                 (else
                  (list (replace-val insn)))))
             instructions)))

    (define (max-list lst)
      (let loop ((l lst) (m 0))
        (if (null? l)
            m
            (loop (cdr l) (max m (car l))))))

    ;; Lower symbolic LIR variables to physical registers or stack slots, patching instruction frame sizes
    (define (lower-symbolic-lir instructions init-si parent-lowered-mappings-box global-lowered-mappings-box captured-vars parameter-vars unboxed?)
      (let* ((all-vars (remove-duplicates (collect-vars instructions)))
             (parameter-mappings (let loop ((as parameter-vars) (idx 0))
                                   (if (null? as)
                                       '()
                                       (cons (cons (car as)
                                                   (if (< idx 6)
                                                       (- 0 (* (+ idx 2) 8))
                                                       (+ 16 (* (- idx 6) 8))))
                                             (loop (cdr as) (+ idx 1))))))
             (parent-mappings (let ((cell (car parent-lowered-mappings-box)))
                                (append parameter-mappings
                                        (if (and cell (car cell))
                                            (car cell)
                                            '()))))
             (locals (filter (lambda (v) (not (assoc v parent-mappings))) all-vars))
             
             ;; 1. Analyze liveness
             (intervals (analyze-liveness instructions locals))
             
             ;; 2. Allocate registers (passing captured-vars to force spill them!)
             (alloc (linear-scan-allocate intervals captured-vars))
             (allocations (car alloc))
             (spills (cadr alloc))
             
             ;; 3. Allocate spill slots (partitioned by boxedness)
             (naive-frame-size-words (calculate-frame-size-from-lir instructions init-si))
             (spill-init-si (- 0 (* naive-frame-size-words 8)))
             (boxed-spills (filter (lambda (v) (not (unboxed? v))) spills))
             (unboxed-spills (filter (lambda (v) (unboxed? v)) spills))
             (boxed-slots (allocate-spill-slots boxed-spills))
             (unboxed-slots (allocate-spill-slots unboxed-spills))
             (boxed-diff (if (null? boxed-slots) 0 (max-list (map cdr boxed-slots))))
             (unboxed-diff (if (null? unboxed-slots) 0 (max-list (map cdr unboxed-slots))))
             (total-diff (+ boxed-diff unboxed-diff))
             
             ;; Convert local slots to absolute stack offsets (starting after all naive slots!)
             (local-slots-offsets
              (append (map (lambda (b)
                             (cons (car b) (- spill-init-si (* (cdr b) 8))))
                           boxed-slots)
                      (map (lambda (b)
                             (cons (car b) (- spill-init-si (* (+ boxed-diff (cdr b)) 8))))
                           unboxed-slots)))
                                        
             ;; Merged mapping to save for child scopes/joinpoints
             (merged-mapping (append allocations
                                     (append local-slots-offsets
                                             parent-mappings))))
        
        ;; Save merged mapping in the parent cell for joinpoints
        (let ((cell (car parent-lowered-mappings-box)))
          (if cell
              (set-car! cell merged-mapping)))
              
        (set-car! global-lowered-mappings-box (append merged-mapping (car global-lowered-mappings-box)))
        
        ;; 4. Rewrite LIR instructions (replace variables and patch frame sizes)
        (let ((lambda-lir (rewrite-lir instructions allocations local-slots-offsets parent-mappings (car global-lowered-mappings-box) spill-init-si boxed-diff total-diff boxed-slots)))
          lambda-lir)))))

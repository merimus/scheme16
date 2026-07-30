(define-library (codegen dsl)
  (export emit-insn
          emit-instructions
          peephole-optimize
          peephole-optimize-fixed-point
          emit-boolean-convert
          emit-boolean-convert-from-al
          boolean-convert-lir
          boolean-convert-from-al-lir
          emit-closure-call
          emit-nursery-allocation-sequence
          active-reg-manager-box)
  (import (scheme base) (scheme write) (scheme cxr))
  (begin
    (define collision-checked-instructions
      '(movq addq subq imulq sarq shlq xorq orq andq leaq movzbq))

    (define (display-tagged-int-positive val port)
      (let ((high (quotient val 100000000))
            (low (remainder val 100000000)))
        (let ((high-val (* high 8))
              (low-val (* low 8)))
          (let ((carry (quotient low-val 100000000))
                (final-low (remainder low-val 100000000)))
            (let ((final-high (+ high-val carry)))
              (if (> final-high 0)
                  (begin
                    (display final-high port)
                    (letrec ((pad (lambda (n digits)
                                    (if (> digits 0)
                                        (begin
                                          (pad (quotient n 10) (- digits 1))
                                          (display (remainder n 10) port))
                                        #f))))
                      (pad final-low 8)))
                  (display final-low port)))))))

    (define (display-tagged-int val port)
      (let ((v (if (number? val) (* val 16) val)))
        (display v port)))

    (define (emit-operand op port)
      (cond
        ((symbol? op)
         (display op port))
        ((string? op)
         (display op port))
        ((integer? op)
         (display op port))
        ((and (list? op) (not (null? op)))
         (cond
           ((eq? (car op) 'imm)
            (display "$" port)
            (let ((v (cadr op)))
              (display v port)))
           ((eq? (car op) 'imm-tagged)
            (display "$" port)
            (display-tagged-int (cadr op) port))
           ((eq? (car op) 'offset)
            (display (cadr op) port)
            (display "(" port)
            (display (caddr op) port)
            (if (not (null? (cdddr op)))
                (begin
                  (display "," port)
                  (display (car (cdddr op)) port)
                  (if (not (null? (cdr (cdddr op))))
                      (begin
                        (display "," port)
                        (display (cadr (cdddr op)) port))
                      #f))
                #f)
            (display ")" port))
           (else
            (error "Unknown operand list structure" op))))
        (else
         (error "Invalid operand type" op))))

    (define (get-imm-val op)
      (cond
        ((number? op) op)
        ((string? op) (string->number op))
        ((and (pair? op) (eq? (car op) 'imm))
         (let ((v (cadr op)))
           (cond
             ((number? v) v)
             ((string? v) (string->number v))
             (else #f))))
        ((and (pair? op) (eq? (car op) 'imm-tagged))
         (let ((v (cadr op)))
           (cond
             ((number? v) (* v 16))
             ((string? v) (let ((n (string->number v))) (if n (* n 16) #f)))
             (else #f))))
        (else #f)))

    (define (large-imm-insn? insn)
      (let ((op-name (car insn)))
        (if (memq op-name '(addq subq cmpq andq orq xorq))
            (let ((ops (cdr insn)))
              (if (and (pair? ops) (pair? (car ops)))
                  (let ((val (get-imm-val (car ops))))
                    (and (number? val)
                         (or (>= val 2147483648)
                             (< val -2147483648))))
                  #f))
            #f)))

    (define (emit-insn insn port)
      (cond
        ((eq? (car insn) 'label)
         (display (cadr insn) port)
         (display ":\n" port))
        ((eq? (car insn) 'raw)
         (display (cadr insn) port))
        ((eq? (car insn) 'comment)
         (display "    # " port)
         (display (cadr insn) port)
         (display "\n" port))
        ((large-imm-insn? insn)
         (display "    movq " port)
         (emit-operand (cadr insn) port)
         (display ", %r11\n" port)
         (display "    " port)
         (display (car insn) port)
         (display " %r11" port)
         (let loop ((rem (cddr insn)))
           (if (not (null? rem))
               (begin
                 (display ", " port)
                 (emit-operand (car rem) port)
                 (loop (cdr rem)))
               #f))
         (display "\n" port))
        (else
         (display "    " port)
         (display (car insn) port)
         (let ((operands (cdr insn)))
           (if (not (null? operands))
               (begin
                 (display " " port)
                 (emit-operand (car operands) port)
                 (let loop ((rem (cdr operands)))
                   (if (not (null? rem))
                       (begin
                         (display ", " port)
                         (emit-operand (car rem) port)
                         (loop (cdr rem)))
                       #f)))
               #f))
         (display "\n" port))))

    (define active-reg-manager-box (cons #f '()))

    (define (string-contains? str sub)
      (let ((len-str (string-length str))
            (len-sub (string-length sub)))
        (letrec ((loop (lambda (i)
                         (if (<= (+ i len-sub) len-str)
                             (if (string=? (substring str i (+ i len-sub)) sub)
                                 #t
                                 (loop (+ i 1)))
                             #f))))
          (loop 0))))

    (define (assert-no-register-collision! insn)
      (let ((rm (car active-reg-manager-box)))
        (if rm
            (let ((active-bindings (car rm)))
              (if (list? active-bindings)
                  (let ((active-regs (map cadr active-bindings)))
                    (if (not (null? active-regs))
                        (letrec ((reg-in-operand?
                                   (lambda (op reg)
                                     (cond
                                       ((eq? op reg) #t)
                                       ((and (list? op) (not (null? op)))
                                        (cond
                                          ((eq? (car op) 'offset) (eq? (caddr op) reg))
                                          (else #f)))
                                       (else #f))))
                                 (check-reg
                                   (lambda (reg)
                                     (let ((reg-str (symbol->string reg)))
                                       (cond
                                         ((eq? (car insn) 'raw)
                                          (if (and (string-contains? (cadr insn) reg-str)
                                                   (not (and (eq? reg '%r12) (string-contains? (cadr insn) "136(%r11)")))
                                                   (not (and (eq? reg '%rbx) (string-contains? (cadr insn) "128(%r11)")))
                                                   (not (and (eq? reg '%r13) (string-contains? (cadr insn) "144(%r11)"))))
                                              (error "Register Collision Violation: raw instruction uses active register manager register" (list 'insn insn 'reg reg))
                                              #f))
                                         ((memq (car insn) collision-checked-instructions)
                                          (if (and (not (null? (cddr insn)))
                                                   (reg-in-operand? (caddr insn) reg))
                                              (let ((entry (let loop ((lst active-bindings))
                                                             (cond
                                                               ((null? lst) #f)
                                                               ((eq? (cadar lst) reg) (car lst))
                                                               (else (loop (cdr lst)))))))
                                                (if entry
                                                    (let ((var (car entry))
                                                          (offset (caddr entry)))
                                                      (if (or (and (eq? (car insn) 'movq)
                                                                   (equal? (cadr insn) '%rax))
                                                              (and (eq? (car insn) 'movq)
                                                                   (equal? (cadr insn) (list 'offset offset '%rbp)))
                                                              (and (eq? (car insn) 'movq)
                                                                   (equal? (caddr insn) (list 'offset offset '%rbp))))
                                                          #f
                                                          (error "Register Collision Violation: instruction overwrites active register manager register" (list 'insn insn 'reg reg))))
                                                    #f))
                                              #f))
                                         ((eq? (car insn) 'popq)
                                          (if (reg-in-operand? (cadr insn) reg)
                                              (error "Register Collision Violation: popq overwrites active register manager register" (list 'insn insn 'reg reg))
                                              #f))
                                         (else #f))))))
                          (for-each check-reg active-regs))
                        #f))
                  #f))
            #f)))

    (define (emit-instructions insns port)
      (let ((check? (car active-reg-manager-box)))
        (let loop ((rem insns))
          (if (not (null? rem))
              (begin
                (if check? (assert-no-register-collision! (car rem)))
                (emit-insn (car rem) port)
                (loop (cdr rem)))
              #f))))

    (define (depends-on? operand reg)
      (cond
        ((eq? operand reg) #t)
        ((and (list? operand) (not (null? operand)))
         (cond
           ((eq? (car operand) 'offset)
            (or (eq? (caddr operand) reg)
                (depends-on? (cadr operand) reg)))
           ((eq? (car operand) 'imm)
            (depends-on? (cadr operand) reg))
           (else #f)))
        (else #f)))

    (define (peephole-optimize insns)
      (let loop ((in insns) (out '()))
        (cond
          ((null? in)
           (reverse out))
          
          ;; Pattern 1: (pushq <src>) directly followed by (popq <dest>)
          ((and (not (null? (cdr in)))
                (eq? (car (car in)) 'pushq)
                (eq? (car (cadr in)) 'popq))
           (let ((src (cadr (car in)))
                 (dest (cadr (cadr in))))
             (if (eq? src dest)
                 (loop (cddr in) out)
                 (loop (cddr in) (cons (list 'movq src dest) out)))))
                 
          ;; Pattern 2: (movq <src> <dest>) where <src> and <dest> are the same
          ((and (eq? (car (car in)) 'movq)
                (not (null? (cdr (car in))))
                (not (null? (cddr (car in))))
                (equal? (cadr (car in)) (caddr (car in))))
           (loop (cdr in) out))

          ;; Pattern 2b: (movq <src> (offset X %rbp)) directly followed by (movq (offset X %rbp) <dest>)
          ((and (not (null? (cdr in)))
                (eq? (car (car in)) 'movq)
                (eq? (car (cadr in)) 'movq)
                (equal? (caddr (car in)) (cadr (cadr in)))
                (pair? (caddr (car in)))
                (eq? (car (caddr (car in))) 'offset))
           (let ((src (cadr (car in)))
                 (dest (caddr (cadr in))))
             (if (equal? src dest)
                 ;; Load is completely redundant
                 (loop (cons (car in) (cddr in)) out)
                 (if (and (symbol? src) (symbol? dest)
                          (not (memq dest '(%rsp %rbp))))
                     ;; Convert memory load to register move
                     (loop (cons (car in) (cons (list 'movq src dest) (cddr in))) out)
                     (loop (cdr in) (cons (car in) out))))))

          ;; Pattern 2c: (addq (imm 0) <dest>) or (subq (imm 0) <dest>)
          ((and (or (eq? (car (car in)) 'addq) (eq? (car (car in)) 'subq))
                (equal? (cadr (car in)) '(imm 0)))
           (loop (cdr in) out))

          ;; Pattern 3: (pushq %rax) followed by (movq <operand> %rax) followed by (popq %rbx)
          ;; Can be optimized to: (movq %rax %rbx) followed by (movq <operand> %rax)
          ;; Provided <operand> does not contain %rbx or %rsp.
          ((and (not (null? (cdr in)))
                (not (null? (cddr in)))
                (eq? (car (car in)) 'pushq)
                (eq? (car (cadr in)) 'movq)
                (let ((snd (cadr in)))
                  (and (not (null? (cdr snd)))
                       (not (null? (cddr snd)))))
                (eq? (caddr (cadr in)) '%rax)
                (eq? (car (caddr in)) 'popq))
           (let ((push-src (cadr (car in)))
                 (mov-src (cadr (cadr in)))
                 (pop-dest (cadr (caddr in))))
             (if (and (not (depends-on? mov-src pop-dest))
                      (not (depends-on? mov-src '%rsp)))
                 (loop (cdddr in) (cons (list 'movq mov-src '%rax) (cons (list 'movq push-src pop-dest) out)))
                 (loop (cdr in) (cons (car in) out)))))
           
          ;; Otherwise, pass through
          (else
           (loop (cdr in) (cons (car in) out))))))

    (define (peephole-optimize-fixed-point insns)
      (let ((opt (peephole-optimize insns)))
        (if (equal? opt insns)
            opt
            (peephole-optimize-fixed-point opt))))

    (define (boolean-convert-from-al-lir)
      '((movzbq %al %rax)
        (shlq (imm 6) %rax)
        (addq (imm 47) %rax)))

    (define (boolean-convert-lir . opt-set-insn)
      (if (pair? opt-set-insn)
          (list (car opt-set-insn)
                '(movzbq %al %rax)
                '(shlq (imm 6) %rax)
                '(addq (imm 47) %rax))
          (boolean-convert-from-al-lir)))

    (define (emit-boolean-convert-from-al port)
      (emit-instructions (boolean-convert-from-al-lir)
                         port))

    (define (emit-boolean-convert port)
      (emit-instructions (boolean-convert-lir '(sete %al))
                         port))

    (define (emit-closure-call num-args port)
      (emit-instructions (list (list 'movq (list 'imm (* num-args 8)) '%rax)
                               '(raw "    call *-1(%r10)\n"))
                          port))

    (define (emit-nursery-allocation-sequence total-bytes label-ok label-ret local-count frame-size-words arg-count)
      (list '(movq %r15 %rax)
            (list 'addq (list 'imm total-bytes) '%rax)
            '(cmpq %r14 %rax)
            (list 'jbe label-ok)
            (list 'safepoint label-ret local-count frame-size-words arg-count)
            (list 'c-call-with-label "scheme_collect_garbage" label-ret local-count frame-size-words arg-count)
            (list 'label label-ok)))
  ))

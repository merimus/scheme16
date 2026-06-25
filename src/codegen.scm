(define-library (codegen)
  (export codegen)
  (import (scheme base)
          (scheme file)
          (scheme write)
          (scheme cxr)
          (scheme inexact)
          (scheme16 compat)
          (codegen context)
          (codegen ast-lir)
          (codegen lir)
          (codegen stackmap)
          (codegen dsl)
          (codegen reg-alloc)
          (analysis)
          (srfi 1))
  (begin
    (define (string-ref-int str k)
      (char->integer (string-ref str k)))

    (define (write-char-int code port)
      (write-char (integer->char code) port))

    (define (round-up-8 n)
      (* (quotient (+ n 1 7) 8) 8))

    (define (string-prefix? prefix str)
      (and (>= (string-length str) (string-length prefix))
           (string=? (substring str 0 (string-length prefix)) prefix)))

    (define (calculate-init-si lir)
      (let ((first-comment (let loop ((insns lir))
                             (cond
                               ((null? insns) #f)
                               ((and (pair? (car insns)) (eq? (caar insns) 'comment))
                                (cadar insns))
                               (else (loop (cdr insns)))))))
        (if (and first-comment (string-prefix? "procedure entry (lambda-rest" first-comment))
            -64
            (let ((reg-count (let loop ((insns lir) (count 0))
                               (cond
                                 ((null? insns) count)
                                 ((and (pair? (car insns))
                                       (eq? (caar insns) 'comment)
                                       (string? (cadar insns))
                                       (string-prefix? "spill argument" (cadar insns)))
                                  (loop (cdr insns) (+ count 1)))
                                 (else (loop (cdr insns) count))))))
              (- -16 (* reg-count 8))))))

    (define (codegen ast port . opt-write-metadata)
      (let* ((lambdas-box (list '()))
             (stackmaps-box (list '()))
             (main-depth (quotient (- 0 (max-stack-depth ast 0)) 8))
             (main-word-count (let ((w (+ 2 main-depth)))
                                (if (= (remainder w 2) 0) w (+ w 1))))
             (frame-size-box (list main-word-count 0 0))
             (closure-metadata-box (list '()))
             (current-proc-box (list 'g16_main))
             (asid-gen (let ((cnt 0)) (lambda (x) (set! cnt (+ cnt 1)) cnt)))
             (strings-box (list '()))
             (flonums-box (list '()))
             (symbols-box (list '()))
             (globals-box (list '()))
             (static-closures-box (list '()))
             (sites-box (list '()))
             (parent-lowered-mappings-box (list #f))
             (global-lowered-mappings-box (list '()))
             (ctx (make-codegen-context
                   lambdas-box
                   stackmaps-box
                   frame-size-box
                   closure-metadata-box
                   current-proc-box
                   asid-gen
                   strings-box
                   flonums-box
                   symbols-box
                   globals-box
                   static-closures-box
                   sites-box
                   parent-lowered-mappings-box)))
        
        ;; Local helper to remove duplicates
        (define (remove-duplicates lst)
          (cond
            ((null? lst) '())
            ((member (car lst) (cdr lst)) (remove-duplicates (cdr lst)))
            (else (cons (car lst) (remove-duplicates (cdr lst))))))

        (define (collect-captured-vars ast)
          (let ((captured '()))
            (define (lambda-free-vars expr)
              (if (eq? (car expr) 'Lambda) (cadddr expr) (car (cddddr expr))))
            (define (rec node)
              (cond
                ((not (pair? node)) #f)
                ((symbol? (car node))
                 (let ((tag (car node)))
                   (cond
                     ((memq tag '(Lambda LambdaRest))
                      (set! captured (append (lambda-free-vars node) captured))
                      (rec (caddr node)))
                     ((eq? tag 'MakeClosure)
                      (let ((fv-syms (map cadr (caddr node))))
                        (set! captured (append fv-syms captured))))
                     ((eq? tag 'Program)
                      (for-each (lambda (b) (rec (cadr b))) (cadr node))
                      (rec (caddr node))
                      (for-each rec (cadddr node)))
                     ((eq? tag 'LambdaLabel)
                      (rec (list-ref node 4)))
                     ((eq? tag 'LambdaRestLabel)
                      (rec (list-ref node 5)))
                     (else
                      (for-each rec (cdr node))))))
                (else
                 (rec (car node))
                 (rec (cdr node)))))
            (rec ast)
            (remove-duplicates captured)))

        (define (emit-escaped-string-payload val)
          (let ((len (string-length val)))
            (letrec ((loop (lambda (i)
                             (if (< i len)
                                 (let ((c (string-ref-int val i)))
                                   (cond
                                     ((= c 10) (display "\\n" port))
                                     ((= c 34) (display "\\\"" port))
                                     ((= c 92) (display "\\\\" port))
                                     (else (write-char-int c port)))
                                   (loop (+ i 1)))
                                 #f))))
              (loop 0))))

        ;; Print debug AST/Env S-expression metadata BEFORE compiling
        (let ((write-metadata (if (null? opt-write-metadata) #t (car opt-write-metadata))))
          (if write-metadata
              (let ((out (open-output-file "build/ast-envs.scm")))
                (if out
                    (begin
                      (write (list 'ast ast) out)
                      (newline out)
                      (close-port out))
                    (void)))
              #f))

        ;; 1. Generate LIR for the top-level main program S-expression
        (let* ((raw-main-lir (ast->lir ast '() -16 ctx))
               (main-lir (lower-symbolic-lir raw-main-lir -16 parent-lowered-mappings-box global-lowered-mappings-box (collect-captured-vars ast) '() variable-unboxed?))
               (main-assembly (lir->assembly main-lir ctx)))
          (set! main-word-count (calculate-frame-size-from-lir main-lir -16))
          
          ;; 2. Loop to compile all lambda procedures registered during ast->lir translations
          (letrec ((compile-all-lambdas
                    (lambda (acc-assembly)
                      (let ((lambdas (car lambdas-box)))
                        (if (null? lambdas)
                            acc-assembly
                            (begin
                              (set-car! lambdas-box '())
                              (let ((next-assembly
                                     (append-map
                                      (lambda (l)
                                        (let* ((lbl (car l))
                                               (thunk (cadr l))
                                               (parent-cell (if (and (pair? (cdr l)) (pair? (cddr l)) (pair? (cdddr l)))
                                                                (cadddr l)
                                                                #f))
                                               (_ (set-car! parent-lowered-mappings-box parent-cell))
                                               (raw-lir (with-exception-handler
                                                           (lambda (e)
                                                             (display "ERROR compiling lambda: " (current-error-port))
                                                             (write l (current-error-port))
                                                             (newline (current-error-port))
                                                             (raise e))
                                                           (lambda () (thunk))))
                                               (init-si (if (and (pair? (cdr l)) (pair? (cddr l)) (integer? (caddr l)))
                                                            (caddr l)
                                                            (calculate-init-si raw-lir)))
                                               (captured-vars (if (and (pair? (cdr l)) (pair? (cddr l)) (pair? (cdddr l)) (pair? (cddddr l)))
                                                                  (list-ref l 4)
                                                                  '()))
                                               (parameter-vars (if (and (pair? (cdr l)) (pair? (cddr l)) (pair? (cdddr l)) (pair? (cddddr l)) (pair? (cdr (cddddr l))))
                                                                   (list-ref l 5)
                                                                   '()))
                                               (lambda-lir (lower-symbolic-lir raw-lir init-si parent-lowered-mappings-box global-lowered-mappings-box captured-vars parameter-vars variable-unboxed?))
                                               (lambda-assembly (lir->assembly lambda-lir ctx)))
                                          lambda-assembly))
                                      lambdas)))
                                (compile-all-lambdas (append acc-assembly next-assembly)))))))))
            (let ((all-lambdas-assembly (compile-all-lambdas '())))
              
              ;; 3. Pre-process allocation sites to register their strings in strings-box BEFORE printing strings-box!
              (let ((sites-assembly-data
                     (map (lambda (site)
                            (let ((id (car site))
                                  (proc-sym (cadr site))
                                  (type-sym (cddr site)))
                              ;; Register strings
                              (let ((proc-lbl (letrec ((loop (lambda (lst)
                                                               (cond
                                                                 ((null? lst) #f)
                                                                 ((string=? (caar lst) (symbol->string proc-sym)) (cadar lst))
                                                                 (else (loop (cdr lst)))))))
                                                (let ((existing (loop (car strings-box))))
                                                  (if existing
                                                      existing
                                                      (let ((new-lbl (gensym)))
                                                        (set-car! strings-box (cons (list (symbol->string proc-sym) new-lbl) (car strings-box)))
                                                        new-lbl)))))
                                    (type-lbl (letrec ((loop (lambda (lst)
                                                               (cond
                                                                 ((null? lst) #f)
                                                                 ((string=? (caar lst) (symbol->string type-sym)) (cadar lst))
                                                                 (else (loop (cdr lst)))))))
                                                (let ((existing (loop (car strings-box))))
                                                  (if existing
                                                      existing
                                                      (let ((new-lbl (gensym)))
                                                        (set-car! strings-box (cons (list (symbol->string type-sym) new-lbl) (car strings-box)))
                                                        new-lbl))))))
                                (list id proc-lbl type-lbl))))
                          (car sites-box))))

                ;; 4. Print the assembly output to the port
                
                ;; Write global symbols
                (display ".globl scheme_entry\n" port)
                (display ".globl scheme_stackmaps\n" port)
                (display ".globl scheme_closure_maps\n" port)
                (display ".section .text\n" port)
                
                ;; Write main procedure entry
                (display "scheme_entry:\n" port)
                (let ((total-frame-size (* (+ main-word-count 1) 8)))
                  (emit-instructions (list '(pushq %rbp)
                                           '(movq %rsp %rbp)
                                           (list 'subq (list 'imm total-frame-size) '%rsp)
                                           (list 'movq '%r13 (list 'offset (- 0 total-frame-size) '%rbp))
                                           '(movq %rbp %r13)) port))
                ;; Initialize all main frame slots to void (19)
                (let ((init-insts
                       (let loop ((i 1) (acc '()))
                         (if (<= i main-word-count)
                             (loop (+ i 1)
                                   (cons (list 'movq '(imm 19) (list 'offset (* i -8) '%rbp))
                                         acc))
                             acc))))
                  (emit-instructions init-insts port))
                (emit-instructions (list '(raw "    movq scheme_entry_frame_size@GOTPCREL(%rip), %rax\n")
                                         (list 'movq (list 'imm main-word-count) '(offset 0 %rax))
                                         '(movq %rdi %r15)
                                         '(movq %rsi %r14)
                                         '(call "scheme_init_symbols")) port)
                
                ;; Print main assembly instructions
                (emit-instructions main-assembly port)
                
                ;; Print main procedure epilogue
                (emit-instructions (list (list 'movq (list 'offset (- 0 (* (+ main-word-count 1) 8)) '%rbp) '%r13)
                                         '(movq %rbp %rsp)
                                         '(popq %rbp)
                                         '(ret)) port)
                
                ;; Print all procedures assembly
                (emit-instructions all-lambdas-assembly port)
                
                ;; Print static stackmaps
                (display ".section .rodata\n" port)
                (display ".balign 8\n" port)
                (display "scheme_stackmaps:\n" port)
                (display "    .quad " port)
                (display (length (car stackmaps-box)) port)
                (display "\n" port)
                (for-each (lambda (sm)
                            (let ((lbl (car sm))
                                  (local-count (cadr sm))
                                  (frame-size-in-words (caddr sm))
                                  (arg-count (cadddr sm)))
                              (display "    .quad " port)
                              (display lbl port)
                              (display "\n" port)
                              (display "    .quad " port)
                              (display local-count port)
                              (display "\n" port)
                              (display "    .quad " port)
                              (display frame-size-in-words port)
                              (display "\n" port)
                              (display "    .quad " port)
                              (display arg-count port)
                              (display "\n" port)))
                          (car stackmaps-box))
                
                ;; Print closure metadata
                (let ((fv-strings-box (cons '() '()))
                      (fv-arrays-box (cons '() '())))
                  (display ".section .data\n" port)
                  (display "scheme_closure_maps:\n" port)
                  (display "    .quad " port)
                  (display (length (car closure-metadata-box)) port)
                  (display "\n" port)
                  (for-each (lambda (cm)
                              (let ((label (car cm))
                                    (fvs (cadr cm)))
                                (let ((arr-lbl (gensym)))
                                  (set-car! fv-arrays-box (cons (cons arr-lbl fvs) (car fv-arrays-box)))
                                  (display "    .quad " port)
                                  (display label port)
                                  (display "\n" port)
                                  (display "    .quad " port)
                                  (display arr-lbl port)
                                  (display "\n" port)
                                  (display "    .quad " port)
                                  (display (length fvs) port)
                                  (display "\n" port))))
                            (car closure-metadata-box))
                  
                  (for-each (lambda (pair)
                              (let ((arr-lbl (car pair))
                                    (fvs (cdr pair)))
                                (display arr-lbl port)
                                (display ":\n" port)
                                (if (null? fvs)
                                    (display "    .quad 0\n" port)
                                    (for-each (lambda (fv)
                                                (let ((fv-lbl (gensym)))
                                                  (set-car! fv-strings-box (cons (cons fv-lbl (symbol->string fv)) (car fv-strings-box)))
                                                  (display "    .quad " port)
                                                  (display fv-lbl port)
                                                  (display "\n" port)))
                                              fvs))))
                            (car fv-arrays-box))
                  
                  (display ".section .rodata\n" port)
                  (for-each (lambda (pair)
                              (let ((lbl (car pair))
                                    (str (cdr pair)))
                                (display lbl port)
                                (display ":\n" port)
                                (display "    .asciz \"" port)
                                (display str port)
                                (display "\"\n" port)))
                            (car fv-strings-box)))
                
                ;; Print scheme_init_symbols function
                (display ".section .text\n" port)
                (display "scheme_init_symbols:\n" port)
                (emit-instructions (list '(pushq %rbp)
                                         '(movq %rsp %rbp)) port)
                (for-each (lambda (pair)
                            (let ((lbl (cdr pair)))
                              (emit-instructions (list (list 'leaq (list 'offset lbl '%rip) '%rdi)) port)
                              (emit-instructions (list '(movq %rsp %r12)
                                                       '(andq (imm -16) %rsp)
                                                       '(call "get_symbol")
                                                       '(movq %r12 %rsp)) port)
                              (emit-instructions (list (list 'movq '%rax (list 'offset (string-append (symbol->string lbl) "_slot") '%rip))) port)))
                          (car symbols-box))
                (emit-instructions (list '(movq %rbp %rsp)
                                         '(popq %rbp)
                                         '(ret)) port)
                
                ;; Print symbol names table in .rodata
                (display ".section .rodata\n" port)
                (display ".globl symbol_names\n" port)
                (display "symbol_names:\n" port)
                (if (null? (car symbols-box))
                    (display "    .quad 0\n" port)
                    (let ((sym-labels (reverse (car symbols-box))))
                      (for-each (lambda (pair)
                                  (let ((lbl (cdr pair)))
                                    (display "    .quad " port)
                                    (display lbl port)
                                    (display "\n" port)))
                                sym-labels)
                      (display "    .quad 0\n" port)
                      (for-each (lambda (pair)
                                  (let ((sym (car pair))
                                        (lbl (cdr pair)))
                                    (display lbl port)
                                    (display ":\n" port)
                                    (display "    .string \"" port)
                                    (display (symbol->string sym) port)
                                    (display "\"\n" port)))
                                sym-labels)))

                ;; Print symbol slots in .data
                (display ".section .data\n" port)
                (for-each (lambda (pair)
                            (let ((lbl (cdr pair)))
                              (display "    .balign 8\n" port)
                              (display (string-append (symbol->string lbl) "_slot:\n") port)
                              (display "    .quad 0\n" port)))
                          (car symbols-box))
                 
                 ;; Print global slots in .data
                 (display ".section .data\n" port)
                 (for-each (lambda (pair)
                             (let ((lbl (cdr pair)))
                               (display "    .balign 8\n" port)
                               (display (string-append (symbol->string lbl) "_slot:\n") port)
                               (display "    .quad 79\n" port)))
                           (car globals-box))

                 ;; Print scheme_global_roots table
                 (display ".globl scheme_global_roots\n" port)
                 (display "scheme_global_roots:\n" port)
                 (display "    .quad " port)
                 (display (length (car globals-box)) port)
                 (display "\n" port)
                 (for-each (lambda (pair)
                             (let ((lbl (cdr pair)))
                               (display "    .quad " port)
                               (display (string-append (symbol->string lbl) "_slot") port)
                               (display "\n" port)))
                           (car globals-box))
                 
                  ;; Print static closures in .data
                  (display ".section .data\n" port)
                  (for-each (lambda (entry)
                              (let ((code-lbl (car entry))
                                    (static-lbl (cadr entry))
                                    (header-val (caddr entry)))
                                (display "    .balign 8\n" port)
                                (display (string-append (symbol->string static-lbl) "_header:\n") port)
                                (display "    .quad " port)
                                (display header-val port)
                                (display "\n" port)
                                (display (string-append (symbol->string static-lbl) ":\n") port)
                                (display "    .quad " port)
                                (display code-lbl port)
                                (display "\n" port)))
                            (car (codegen-context-static-closures-list ctx)))
                 
                 ;; Print string literal data in .rodata
                (display ".section .rodata\n" port)
                (for-each (lambda (pair)
                            (let ((str (car pair))
                                  (lbl (cadr pair)))
                              (display "    .balign 8\n" port)
                              ;; String header
                              (let* ((len (string-length str))
                                     (aligned-len (round-up-8 len))
                                     (header (+ (* aligned-len 16) 2))) ;; TYPE_STRING = 2
                                (display "    .quad " port)
                                (display header port)
                                (display "\n" port))
                              (display (string-append (symbol->string lbl) ":\n") port)
                              (display "    .ascii \"" port)
                              (emit-escaped-string-payload str)
                              (display "\\0\"\n" port)))
                          (car strings-box))
                
                ;; Print float literal data in .rodata
                (for-each (lambda (pair)
                            (let ((val (car pair))
                                  (lbl (cdr pair)))
                              (display "    .balign 8\n" port)
                              (display "    .quad 134\n" port)
                              (display (string-append (symbol->string lbl) ":\n") port)
                              (display "    .double " port)
                              (cond
                                ((nan? val) (display "0rNaN" port))
                                ((infinite? val)
                                 (if (> val 0.0)
                                     (display "0rInf" port)
                                     (display "0r-Inf" port)))
                                (else (display val port)))
                              (display "\n" port)))
                          (car flonums-box))
                
                ;; Print allocation sites metadata table
                (display ".section .rodata\n" port)
                (display ".globl scheme_allocation_sites\n" port)
                (display ".balign 8\n" port)
                (display "scheme_allocation_sites:\n" port)
                (for-each (lambda (site-data)
                            (let ((id (car site-data))
                                  (proc-lbl (cadr site-data))
                                  (type-lbl (caddr site-data)))
                              (display "    .long " port)
                              (display id port)
                              (display "\n" port)
                              (display "    .zero 4\n" port)
                              (display "    .quad " port)
                              (display proc-lbl port)
                              (display "\n" port)
                              (display "    .quad " port)
                              (display type-lbl port)
                              (display "\n" port)))
                          sites-assembly-data)
                (display ".globl scheme_allocation_site_count\n" port)
                (display ".balign 4\n" port)
                (display "scheme_allocation_site_count:\n" port)
                (display "    .long " port)
                (display (length (car sites-box)) port)
                (display "\n" port)
                
                ;; Print debug AST/Env S-expression metadata
                (let ((write-metadata (if (null? opt-write-metadata) #t (car opt-write-metadata))))
                  (if write-metadata
                      (let ((out (open-output-file "build/ast-envs.scm")))
                        (if out
                            (begin
                              (write (list 'ast ast) out)
                              (newline out)
                              (write (list 'environments (car closure-metadata-box)) out)
                              (newline out)
                              (close-port out))
                            (void)))
                      #f))))))))))

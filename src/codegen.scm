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
          (scheme16 constants)
          (srfi 1)
          (srfi 69)
          (scheme16 ast-utils))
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

    (define (codegen ast port . opt-args)
      (let* ((opt-write-metadata (if (null? opt-args) #t (car opt-args)))
             (opt-source-file (if (and (pair? opt-args) (pair? (cdr opt-args)))
                                  (cadr opt-args)
                                  #f))
             (lambdas-box (list '()))
             (stackmaps-box (list '()))
             (main-depth (quotient (- 0 (max-stack-depth ast 0 '())) 8))
             (main-word-count (let ((w (max 4 (+ 2 main-depth))))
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
             (global-lowered-mappings-box (list (make-hash-table eq?)))
             (files-box (list (if (and (string? opt-source-file) (not (string=? opt-source-file "")))
                                  (list (cons opt-source-file 1))
                                  '())))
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
                   parent-lowered-mappings-box
                   files-box)))
        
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

        (define (emit-asciz str)
          (display "    .asciz \"" port)
          (emit-escaped-string-payload (if (string? str) str "unknown"))
          (display "\"\n" port))

        ;; Print debug AST/Env S-expression metadata BEFORE compiling
        (let ((write-metadata opt-write-metadata))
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
               (main-lir (lower-symbolic-lir raw-main-lir -16 parent-lowered-mappings-box global-lowered-mappings-box (collect-captured-vars ast) '() variable-unboxed? '()))
               (calc (calculate-frame-size-from-lir main-lir -16))
               (w (max (car frame-size-box) (+ calc 1) main-word-count))
               (even-w (if (= (remainder w 2) 0) w (+ w 1)))
               (_ (begin
                    (set! main-word-count even-w)
                    (set-car! frame-size-box main-word-count)))
               (main-assembly (lir->assembly main-lir ctx)))
          
          ;; 2. Loop to compile all lambda procedures registered during ast->lir translations
          (let ((debug-proc-labels-box (cons '() '()))
                (subprograms-box (cons '() '())))
            (letrec ((compile-all-lambdas
                      (lambda (acc-assembly)
                        (let ((lambdas (car lambdas-box)))
                          (if (null? lambdas)
                              (reverse acc-assembly)
                              (begin
                                (set-car! lambdas-box '())
                                (let ((new-acc
                                       (let loop ((l lambdas) (acc acc-assembly))
                                         (if (null? l)
                                             acc
                                             (let* ((entry (car l))
                                                    (lbl (car entry))
                                                    (_ (set-car! debug-proc-labels-box (cons lbl (car debug-proc-labels-box))))
                                                    (thunk (cadr entry))
                                                    (parent-cell (if (and (pair? (cdr entry)) (pair? (cddr entry)) (pair? (cdddr entry)))
                                                                     (cadddr entry)
                                                                     #f))
                                                    (_ (set-car! parent-lowered-mappings-box parent-cell))
                                                    (raw-lir (with-exception-handler
                                                                (lambda (e)
                                                                  (display "ERROR compiling lambda: " (current-error-port))
                                                                  (write entry (current-error-port))
                                                                  (newline (current-error-port))
                                                                  (raise e))
                                                                (lambda () (thunk))))
                                                    (init-si (if (and (pair? (cdr entry)) (pair? (cddr entry)) (integer? (caddr entry)))
                                                                 (caddr entry)
                                                                 (calculate-init-si raw-lir)))
                                                    (captured-vars (if (and (pair? (cdr entry)) (pair? (cddr entry)) (pair? (cdddr entry)) (pair? (cddddr entry)))
                                                                       (list-ref entry 4)
                                                                       '()))
                                                    (parameter-vars (if (and (pair? (cdr entry)) (pair? (cddr entry)) (pair? (cdddr entry)) (pair? (cddddr entry)) (pair? (cdr (cddddr entry))))
                                                                        (list-ref entry 5)
                                                                        '()))
                                                    (dbg (if (and (pair? (cdr entry)) (pair? (cddr entry)) (pair? (cdddr entry)) (pair? (cddddr entry)) (pair? (cdr (cddddr entry))) (pair? (cddr (cddddr entry))))
                                                             (list-ref entry 6)
                                                             #f))
                                                    (is-rest? (if (and (pair? (cdr entry)) (pair? (cddr entry)) (pair? (cdddr entry)) (pair? (cddddr entry)) (pair? (cdr (cddddr entry))) (pair? (cddr (cddddr entry))) (pair? (cdddr (cddddr entry))))
                                                                  (list-ref entry 7)
                                                                  #f))
                                                    (_ (if (not (integer? (caddr entry)))
                                                           (let* ((proc-name (extract-dwarf-name dbg))
                                                                  (loc-info (extract-dwarf-loc dbg))
                                                                  (file-id (if loc-info (get-file-id (car loc-info) ctx) 1))
                                                                  (line (if loc-info (cadr loc-info) 1))
                                                                  (params (if (list? parameter-vars) parameter-vars '())))
                                                             (set-car! subprograms-box
                                                                       (cons (list proc-name file-id line lbl (string->symbol (string-append ".Lend_" (symbol->string lbl))) params is-rest?)
                                                                             (car subprograms-box))))
                                                           #f))
                                                    (lambda-lir (lower-symbolic-lir raw-lir init-si parent-lowered-mappings-box global-lowered-mappings-box captured-vars parameter-vars variable-unboxed?))
                                                    (lambda-assembly (lir->assembly lambda-lir ctx)))
                                               (loop (cdr l)
                                                     (let push-loop ((insns lambda-assembly) (in-acc acc))
                                                       (if (null? insns)
                                                           in-acc
                                                           (push-loop (cdr insns) (cons (car insns) in-acc))))))))))
                                  (compile-all-lambdas new-acc))))))))
            (let ((all-lambdas-assembly (compile-all-lambdas '())))
              
              ;; 3. Pre-process allocation sites to register their strings in strings-box BEFORE printing strings-box!
              (let ((sites-assembly-data
                     (map (lambda (site)
                            (let ((id (car site))
                                  (proc-sym (if (and (pair? (cdr site)) (symbol? (cadr site))) (cadr site) 'scheme_entry))
                                  (type-sym (if (symbol? (cddr site)) (cddr site) 'unknown)))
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
                (reset-emitted-dwarf-files!)
                
                ;; Write global symbols
                (display ".globl scheme_entry\n" port)
                (display ".globl scheme_stackmaps\n" port)
                (display ".globl scheme_closure_maps\n" port)
                (display ".section .text\n" port)
                (display ".Lscheme16_text_start:\n" port)
                (let* ((files (car (codegen-context-files-list ctx)))
                       (p-filename (cond
                                     ((and (string? opt-source-file) (not (string=? opt-source-file "")))
                                      opt-source-file)
                                     ((not (null? files))
                                      (caar (reverse files)))
                                     ((get-current-read-filename)
                                      (get-current-read-filename))
                                     (else "scheme_program.scm")))
                       (p-file-id (if (and (string? opt-source-file) (not (string=? opt-source-file "")))
                                      1
                                      (if (null? files) 1 (cdar (reverse files))))))
                  (display "    .file " port)
                  (display p-file-id port)
                  (display " \"" port)
                  (display p-filename port)
                  (display "\"\n" port)
                  (mark-dwarf-file-emitted! p-file-id)
                  (display "    .loc " port)
                  (display p-file-id port)
                  (display " 1 0\n" port))
                (display "    .type scheme_entry, @function\n" port)
                
                ;; Write main procedure entry
                (display "scheme_entry:\n" port)
                (let ((total-frame-size (* main-word-count 8)))
                  (emit-instructions (list '(cfi ".cfi_startproc")
                                           '(pushq %rbp)
                                           '(cfi ".cfi_def_cfa_offset 16")
                                           '(cfi ".cfi_offset %rbp, -16")
                                           '(movq %rsp %rbp)
                                           '(cfi ".cfi_def_cfa_register %rbp")
                                           (list 'subq (list 'imm total-frame-size) '%rsp)
                                           (list 'movq '%r13 (list 'offset (- 0 total-frame-size) '%rbp))
                                           (list 'cfi (string-append ".cfi_offset %r13, " (number->string (- 0 total-frame-size))))
                                           '(movq %rbp %r13)) port))
                ;; Initialize all main frame slots to nil (val-nil) except the last slot reserved for %r13
                (let ((init-insts
                       (let loop ((i 1) (acc '()))
                         (if (< i main-word-count)
                             (loop (+ i 1)
                                   (cons (list 'movq (list 'imm val-nil) (list 'offset (* i -8) '%rbp))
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
                (emit-instructions (list (list 'movq (list 'offset (- 0 (* main-word-count 8)) '%rbp) '%r13)
                                         '(cfi ".cfi_restore %r13")
                                         '(movq %rbp %rsp)
                                         '(popq %rbp)
                                         '(cfi ".cfi_def_cfa %rsp, 8")
                                         '(ret)
                                         '(label .Lend_scheme_entry)
                                         '(raw "    .size scheme_entry, .Lend_scheme_entry - scheme_entry\n")
                                         '(cfi ".cfi_endproc")) port)
                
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
                (display "    .type scheme_init_symbols, @function\n" port)
                (display "scheme_init_symbols:\n" port)
                (emit-instructions (list '(cfi ".cfi_startproc")
                                         '(pushq %rbp)
                                         '(cfi ".cfi_def_cfa_offset 16")
                                         '(cfi ".cfi_offset %rbp, -16")
                                         '(movq %rsp %rbp)
                                         '(cfi ".cfi_def_cfa_register %rbp")) port)
                (for-each (lambda (pair)
                            (let ((lbl (cdr pair)))
                              (emit-instructions (list (list 'leaq (list 'offset lbl '%rip) '%rdi)) port)
                              (emit-instructions (list '(movq %rsp %r11)
                                                       '(subq (imm 8) %rsp)
                                                       '(andq (imm -16) %rsp)
                                                       '(movq %r11 (offset 0 %rsp))
                                                       '(call "get_symbol")
                                                       '(movq (offset 0 %rsp) %rsp)) port)
                              (emit-instructions (list (list 'movq '%rax (list 'offset (string-append (symbol->string lbl) "_slot") '%rip))) port)))
                          (car symbols-box))
                (emit-instructions (list '(movq %rbp %rsp)
                                         '(popq %rbp)
                                         '(cfi ".cfi_def_cfa %rsp, 8")
                                         '(ret)
                                         (list 'raw "    .size scheme_init_symbols, . - scheme_init_symbols\n")
                                         '(cfi ".cfi_endproc")) port)
                (display ".Lscheme16_text_end:\n" port)
                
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
                               (display (string-append "    .quad " (number->string val-void) "\n") port)))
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
                                     (header (make-heap-header len heap-type-string)))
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
                              (display (string-append "    .quad " (number->string header-flonum) "\n") port)
                              (display (string-append (symbol->string lbl) ":\n") port)
                              (cond
                                ((nan? val)
                                 (display "    .quad 0x7ff8000000000000\n" port))
                                ((infinite? val)
                                 (if (> val 0.0)
                                     (display "    .quad 0x7ff0000000000000\n" port)
                                     (display "    .quad 0xfff0000000000000\n" port)))
                                (else
                                 (display "    .double " port)
                                 (display val port)
                                 (display "\n" port)))))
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
                
                ;; Print procedure debug symbols table in .rodata
                (display ".section .rodata\n" port)
                (display ".globl scheme_debug_symbols_count\n" port)
                (display ".balign 8\n" port)
                (display "scheme_debug_symbols_count:\n" port)
                (display "    .quad " port)
                (display (+ 1 (length (car debug-proc-labels-box))) port)
                (display "\n" port)
                (display ".globl scheme_debug_symbol_table\n" port)
                (display ".balign 8\n" port)
                (display "scheme_debug_symbol_table:\n" port)
                (display "    .quad scheme_entry, .Ldbg_scheme_entry\n" port)
                (let ((dbg-entries (map (lambda (lbl)
                                           (let ((dbg-str-lbl (gensym)))
                                             (list lbl dbg-str-lbl (get-symbol-lineage lbl))))
                                         (car debug-proc-labels-box))))
                  (for-each (lambda (e)
                              (display "    .quad " port)
                              (display (car e) port)
                              (display ", " port)
                              (display (cadr e) port)
                              (display "\n" port))
                            dbg-entries)
                  (display ".Ldbg_scheme_entry:\n    .string \"scheme_entry\"\n" port)
                  (for-each (lambda (e)
                              (display (cadr e) port)
                              (display ":\n    .string \"" port)
                              (display (caddr e) port)
                              (display "\"\n" port))
                            dbg-entries))
                
                ;; 5. Print DWARF 5 Debug Information Sections (.debug_abbrev and .debug_info)
                (let* ((files (car (codegen-context-files-list ctx)))
                       (primary-filename (cond
                                           ((and (string? opt-source-file) (not (string=? opt-source-file "")))
                                            opt-source-file)
                                           ((not (null? files))
                                            (caar (reverse files)))
                                           ((get-current-read-filename)
                                            (get-current-read-filename))
                                           (else "scheme_program.scm")))
                       (primary-file-id (if (and (string? opt-source-file) (not (string=? opt-source-file "")))
                                            1
                                            (if (null? files)
                                                1
                                                (cdar (reverse files))))))
                  ;; Add scheme_entry as the first subprogram
                  (set-car! subprograms-box
                            (cons (list "scheme_entry" primary-file-id 1 'scheme_entry '.Lend_scheme_entry '() #f)
                                  (car subprograms-box)))

                  (display ".section .debug_line,\"\",@progbits\n" port)
                  (display ".Ldebug_line0:\n" port)
                  (display ".section .debug_abbrev,\"\",@progbits\n" port)
                  (display ".Labbrev_start:\n" port)
                  ;; Abbrev 1: DW_TAG_compile_unit
                  (display "    .uleb128 1\n" port)
                  (display "    .uleb128 0x11\n" port) ; DW_TAG_compile_unit
                  (display "    .byte 1\n" port)        ; DW_CHILDREN_yes
                  (display "    .uleb128 0x25\n    .uleb128 0x08\n" port) ; DW_AT_producer DW_FORM_string
                  (display "    .uleb128 0x13\n    .uleb128 0x05\n" port) ; DW_AT_language DW_FORM_data2
                  (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
                  (display "    .uleb128 0x11\n    .uleb128 0x01\n" port) ; DW_AT_low_pc DW_FORM_addr
                  (display "    .uleb128 0x12\n    .uleb128 0x07\n" port) ; DW_AT_high_pc DW_FORM_data8
                  (display "    .uleb128 0x10\n    .uleb128 0x17\n" port) ; DW_AT_stmt_list DW_FORM_sec_offset
                  (display "    .byte 0, 0\n" port)

                  ;; Abbrev 2: DW_TAG_base_type
                  (display "    .uleb128 2\n" port)
                  (display "    .uleb128 0x24\n" port) ; DW_TAG_base_type
                  (display "    .byte 0\n" port)        ; DW_CHILDREN_no
                  (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
                  (display "    .uleb128 0x0b\n    .uleb128 0x0b\n" port) ; DW_AT_byte_size DW_FORM_data1
                  (display "    .uleb128 0x3e\n    .uleb128 0x0b\n" port) ; DW_AT_encoding DW_FORM_data1
                  (display "    .byte 0, 0\n" port)

                  ;; Abbrev 3: DW_TAG_subprogram (no children)
                  (display "    .uleb128 3\n" port)
                  (display "    .uleb128 0x2e\n" port) ; DW_TAG_subprogram
                  (display "    .byte 0\n" port)        ; DW_CHILDREN_no
                  (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
                  (display "    .uleb128 0x3a\n    .uleb128 0x0f\n" port) ; DW_AT_decl_file DW_FORM_udata
                  (display "    .uleb128 0x3b\n    .uleb128 0x0f\n" port) ; DW_AT_decl_line DW_FORM_udata
                  (display "    .uleb128 0x11\n    .uleb128 0x01\n" port) ; DW_AT_low_pc DW_FORM_addr
                  (display "    .uleb128 0x12\n    .uleb128 0x07\n" port) ; DW_AT_high_pc DW_FORM_data8
                  (display "    .uleb128 0x40\n    .uleb128 0x18\n" port) ; DW_AT_frame_base DW_FORM_exprloc
                  (display "    .byte 0, 0\n" port)

                  ;; Abbrev 4: DW_TAG_subprogram (has children)
                  (display "    .uleb128 4\n" port)
                  (display "    .uleb128 0x2e\n" port) ; DW_TAG_subprogram
                  (display "    .byte 1\n" port)        ; DW_CHILDREN_yes
                  (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
                  (display "    .uleb128 0x3a\n    .uleb128 0x0f\n" port) ; DW_AT_decl_file DW_FORM_udata
                  (display "    .uleb128 0x3b\n    .uleb128 0x0f\n" port) ; DW_AT_decl_line DW_FORM_udata
                  (display "    .uleb128 0x11\n    .uleb128 0x01\n" port) ; DW_AT_low_pc DW_FORM_addr
                  (display "    .uleb128 0x12\n    .uleb128 0x07\n" port) ; DW_AT_high_pc DW_FORM_data8
                  (display "    .uleb128 0x40\n    .uleb128 0x18\n" port) ; DW_AT_frame_base DW_FORM_exprloc
                  (display "    .byte 0, 0\n" port)

                  ;; Abbrev 5: DW_TAG_formal_parameter
                  (display "    .uleb128 5\n" port)
                  (display "    .uleb128 0x05\n" port) ; DW_TAG_formal_parameter
                  (display "    .byte 0\n" port)        ; DW_CHILDREN_no
                  (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
                  (display "    .uleb128 0x49\n    .uleb128 0x13\n" port) ; DW_AT_type DW_FORM_ref4
                  (display "    .uleb128 0x02\n    .uleb128 0x18\n" port) ; DW_AT_location DW_FORM_exprloc
                  (display "    .byte 0, 0\n" port)

                  (display "    .byte 0\n" port) ; End of abbreviations

                  (display ".section .debug_info,\"\",@progbits\n" port)
                  (display ".Lcu_begin:\n" port)
                  (display "    .long .Lcu_end - .Lcu_start\n" port)
                  (display ".Lcu_start:\n" port)
                  (display "    .short 5\n" port)       ; DWARF version 5
                  (display "    .byte 1\n" port)        ; DW_UT_compile
                  (display "    .byte 8\n" port)        ; address_size = 8
                  (display "    .long .Labbrev_start\n" port)

                  ;; Root compile unit DIE
                  (display "    .uleb128 1\n" port)
                  (emit-asciz "Scheme16 1.0 (R7RS-Small Native Compiler)")
                  (display "    .short 0x000c\n" port) ; DW_LANG_Scheme
                  (emit-asciz primary-filename)
                  (display "    .quad .Lscheme16_text_start\n" port)
                  (display "    .quad .Lscheme16_text_end - .Lscheme16_text_start\n" port)
                  (display "    .long .Ldebug_line0\n" port)        ; DW_AT_stmt_list

                  ;; Base type scheme_val
                  (display ".Ltype_scheme_val:\n" port)
                  (display "    .uleb128 2\n" port)
                  (emit-asciz "scheme_val")
                  (display "    .byte 8\n" port)
                  (display "    .byte 7\n" port)        ; DW_ATE_unsigned

                  ;; Emit each subprogram
                  (for-each
                    (lambda (sub)
                      (let* ((proc-name (list-ref sub 0))
                             (file-id (list-ref sub 1))
                             (line (list-ref sub 2))
                             (lbl (list-ref sub 3))
                             (end-lbl (list-ref sub 4))
                             (params (list-ref sub 5))
                             (is-rest? (list-ref sub 6)))
                        (if (null? params)
                            ;; Abbrev 3: subprogram without children
                            (begin
                              (display "    .uleb128 3\n" port)
                              (emit-asciz proc-name)
                              (display "    .uleb128 " port) (display file-id port) (display "\n" port)
                              (display "    .uleb128 " port) (display line port) (display "\n" port)
                              (display "    .quad " port) (display lbl port) (display "\n" port)
                              (display "    .quad " port) (display end-lbl port) (display " - " port) (display lbl port) (display "\n" port)
                              (display "    .uleb128 1\n" port)
                              (display "    .byte 0x56\n" port)) ; DW_OP_reg6 (%rbp)
                            ;; Abbrev 4: subprogram with children
                            (begin
                              (display "    .uleb128 4\n" port)
                              (emit-asciz proc-name)
                              (display "    .uleb128 " port) (display file-id port) (display "\n" port)
                              (display "    .uleb128 " port) (display line port) (display "\n" port)
                              (display "    .quad " port) (display lbl port) (display "\n" port)
                              (display "    .quad " port) (display end-lbl port) (display " - " port) (display lbl port) (display "\n" port)
                              (display "    .uleb128 1\n" port)
                              (display "    .byte 0x56\n" port) ; DW_OP_reg6 (%rbp)
                              (let loop ((ps params) (idx 0))
                                (if (not (null? ps))
                                    (let* ((p (car ps))
                                           (param-name (let ((lin (get-symbol-lineage p)))
                                                         (cond
                                                           ((symbol? lin) (symbol->string lin))
                                                           ((string? lin) lin)
                                                           ((symbol? p) (symbol->string p))
                                                           (else "arg"))))
                                           (offset (if (< idx 6)
                                                       (- 0 (* (+ idx 2) 8))
                                                       (+ 16 (* (- idx 6) 8))))
                                           (start-loc (string-append ".Lstart_loc_" (symbol->string lbl) "_" (number->string idx)))
                                           (end-loc (string-append ".Lend_loc_" (symbol->string lbl) "_" (number->string idx))))
                                      (display "    .uleb128 5\n" port) ; DW_TAG_formal_parameter
                                      (emit-asciz param-name)
                                      (display "    .long .Ltype_scheme_val - .Lcu_begin\n" port)
                                      (display "    .uleb128 " port) (display end-loc port) (display " - " port) (display start-loc port) (display "\n" port)
                                      (display start-loc port) (display ":\n" port)
                                      (display "    .byte 0x91\n" port) ; DW_OP_fbreg
                                      (display "    .sleb128 " port) (display offset port) (display "\n" port)
                                      (display end-loc port) (display ":\n" port)
                                      (loop (cdr ps) (+ idx 1)))))
                              (display "    .byte 0\n" port))))) ; End of subprogram children
                    (reverse (car subprograms-box)))

                  (display "    .byte 0\n" port) ; End of compile unit children
                  (display ".Lcu_end:\n" port))
                
                ;; Print debug AST/Env S-expression metadata
                (let ((write-metadata opt-write-metadata))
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
                      #f)))))))))))

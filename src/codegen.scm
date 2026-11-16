(define-library (codegen)
  (export codegen
          emit-elf64-from-codegen
          codegen->memory-module
          jit-build-module-from-codegen
          jit-execute-from-codegen)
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
          (codegen emit-tables)
          (codegen emit-dwarf)
          (codegen emit-elf)
          (analysis)
          (scheme16 constants)
          (srfi 1)
          (srfi 69)
          (scheme16 ast-utils))
  (begin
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
             (opt-emit-obj (if (and (pair? opt-args) (pair? (cdr opt-args)) (pair? (cddr opt-args)))
                               (caddr opt-args)
                               #f))
             (opt-mod-prefix (if (and (pair? opt-args) (pair? (cdr opt-args)) (pair? (cddr opt-args)) (pair? (cdddr opt-args)))
                                 (cadddr opt-args)
                                 #f))
             (opt-imported-prefixes (if (and (pair? opt-args) (pair? (cdr opt-args)) (pair? (cddr opt-args)) (pair? (cdddr opt-args)) (pair? (cddddr opt-args)))
                                        (car (cddddr opt-args))
                                        '()))
             (opt-freestanding? (if (and (pair? opt-args) (pair? (cdr opt-args)) (pair? (cddr opt-args)) (pair? (cdddr opt-args)) (pair? (cddddr opt-args)) (pair? (cdr (cddddr opt-args))))
                                    (cadr (cddddr opt-args))
                                    #f))
             (opt-thread-getter (if (and (pair? opt-args) (pair? (cdr opt-args)) (pair? (cddr opt-args)) (pair? (cdddr opt-args)) (pair? (cddddr opt-args)) (pair? (cdr (cddddr opt-args))) (pair? (cddr (cddddr opt-args))))
                                    (caddr (cddddr opt-args))
                                    #f))
             (opt-no-simd? (if (and (pair? opt-args) (pair? (cdr opt-args)) (pair? (cddr opt-args)) (pair? (cdddr opt-args)) (pair? (cddddr opt-args)) (pair? (cdr (cddddr opt-args))) (pair? (cddr (cddddr opt-args))) (pair? (cdddr (cddddr opt-args))))
                               (car (cdddr (cddddr opt-args)))
                               #f))
             (opt-imported-raw-fns (let ((tail (if (> (length opt-args) 8) (list-ref opt-args 8) '())))
                                     (if (list? tail) tail '())))
             (opt-gc-pending (if (> (length opt-args) 9) (list-ref opt-args 9) #f))
             (opt-in-c-runtime (if (> (length opt-args) 10) (list-ref opt-args 10) #f))
             (main-depth (quotient (- 0 (max-stack-depth ast 0 '())) 8))
             (main-word-count (let ((w (max 4 (+ 2 main-depth))))
                                (if (= (remainder w 2) 0) w (+ w 1))))
             (ctx (make-new-codegen-context main-word-count opt-source-file))
             (_ (begin
                  (codegen-context-set-module-prefix! ctx opt-mod-prefix)
                  (codegen-context-set-imported-prefixes! ctx opt-imported-prefixes)
                  (codegen-context-set-freestanding! ctx opt-freestanding?)
                  (when opt-thread-getter
                    (codegen-context-set-freestanding-thread-getter! ctx opt-thread-getter))
                  (when opt-gc-pending
                    (codegen-context-set-freestanding-gc-pending! ctx opt-gc-pending))
                  (when opt-in-c-runtime
                    (codegen-context-set-freestanding-in-c-runtime! ctx opt-in-c-runtime))
                  (codegen-context-set-no-simd! ctx opt-no-simd?)
                  (codegen-context-set-imported-raw-fns! ctx opt-imported-raw-fns)))
             (reserved-callee-regs
              (let ((strategy (codegen-context-freestanding-thread-getter ctx)))
                (if (and strategy
                         (pair? strategy)
                         (eq? (car strategy) 'reg)
                         (eq? (cadr strategy) '%r12))
                    '(%rbx)
                    '(%rbx %r12))))
             (parent-lowered-mappings-box (codegen-context-parent-cell ctx))
             (global-lowered-mappings-box (list (make-hash-table eq?))))

        ;; 1. Generate LIR for the top-level main program S-expression
        (let* ((patch-main-lir-safepoints
                (lambda (insns local-words frame-words)
                  (let loop ((l insns) (acc '()))
                    (if (null? l)
                        (reverse acc)
                        (let ((insn (car l)))
                          (cond
                            ((and (pair? insn) (eq? (car insn) 'safepoint))
                             (loop (cdr l)
                                   (cons (list 'safepoint (cadr insn) local-words frame-words (list-ref insn 4))
                                         acc)))
                            ((and (pair? insn) (eq? (car insn) 'cooperative-gc-check))
                             (loop (cdr l)
                                   (cons (list 'cooperative-gc-check (cadr insn) local-words frame-words)
                                         acc)))
                            ((and (pair? insn) (eq? (car insn) 'c-call-with-label))
                             (loop (cdr l)
                                   (cons (list 'c-call-with-label (cadr insn) (caddr insn) local-words frame-words (list-ref insn 5))
                                         acc)))
                            ((and (pair? insn) (eq? (car insn) 'c-call-blocking))
                             (loop (cdr l)
                                   (cons (list 'c-call-blocking (cadr insn) (caddr insn) local-words frame-words (list-ref insn 5))
                                         acc)))
                            ((and (pair? insn) (eq? (car insn) 'box-flonum))
                             (loop (cdr l)
                                   (cons (list 'box-flonum (cadr insn) (caddr insn) (cadddr insn) local-words frame-words (list-ref insn 6) (list-ref insn 7))
                                         acc)))
                            (else
                             (loop (cdr l) (cons insn acc)))))))))
               (split-lir-at-marker
                (lambda (insns marker)
                  (let loop ((l insns) (before '()))
                    (cond
                      ((null? l) (cons (reverse before) '()))
                      ((equal? (car l) marker) (cons (reverse before) (cdr l)))
                      (else (loop (cdr l) (cons (car l) before)))))))
               (strip-join-point-meta
                (lambda (insns debug-proc-labels-box)
                  (let loop ((l insns) (acc '()))
                    (if (null? l)
                        (reverse acc)
                        (let ((insn (car l)))
                          (if (and (pair? insn) (eq? (car insn) 'join-point-meta))
                              (begin
                                (set-car! debug-proc-labels-box (cons (cadr insn) (car debug-proc-labels-box)))
                                (loop (cdr l) acc))
                              (loop (cdr l) (cons insn acc))))))))
               (main-parent-cell (list #f))
               (main-ctx (derive-lambda-codegen-context ctx (codegen-context-frame-size ctx) (codegen-context-current-proc ctx) main-parent-cell))
               (main-split-marker (list 'comment "__MAIN_JOIN_POINTS_SPLIT__"))
               (raw-main-only-lir (ast->lir ast '() -16 main-ctx))
               (main-jp-res (extract-join-points-lir! main-ctx))
               (main-join-labels (car main-jp-res))
               (main-joins-raw-lir (cdr main-jp-res))
               (raw-main-lir (if (null? main-joins-raw-lir)
                                 raw-main-only-lir
                                 (append raw-main-only-lir (list main-split-marker) main-joins-raw-lir)))
               (lowered-main-lir (lower-symbolic-lir raw-main-lir -16 (list main-parent-cell) global-lowered-mappings-box (append (collect-captured-vars ast) (collect-join-point-free-vars ast)) '() variable-unboxed? '()))
               (calc (calculate-frame-size-from-lir lowered-main-lir -16))
               (w (max (codegen-context-frame-size-val ctx) (+ calc 1) main-word-count))
               (even-w (if (= (remainder w 2) 0) w (+ w 1)))
               (main-pdata (car main-parent-cell))
               (computed-local-words
                 (if (and (pair? main-pdata) (pair? (cdr main-pdata)) (pair? (cddr main-pdata)) (integer? (cadddr main-pdata)))
                     (cadddr main-pdata)
                     even-w))
               (main-local-words (min (max 0 (- even-w 1)) computed-local-words))
               (_ (begin
                    (set! main-word-count even-w)
                    (codegen-context-set-frame-size-val! ctx main-word-count)
                    (when (pair? main-pdata)
                      (set-car! main-parent-cell (list (car main-pdata) (cadr main-pdata) main-word-count main-local-words)))))
               (patched-main-lir (patch-main-lir-safepoints lowered-main-lir main-local-words main-word-count))
               (main-lir-parts (split-lir-at-marker patched-main-lir main-split-marker))
               (main-lir (car main-lir-parts))
               (main-joins-lir (cdr main-lir-parts))
               (main-assembly (lir->assembly main-lir ctx))
               (main-joins-assembly (if (null? main-joins-lir) '() (lir->assembly main-joins-lir ctx))))

          ;; 2. Loop to compile all lambda procedures registered during ast->lir translations
          (let ((debug-proc-labels-box (cons main-join-labels '()))
                (subprograms-box (cons '() '())))
            (letrec ((compile-all-lambdas
                      (lambda (acc-assembly)
                        (let ((lambdas (codegen-context-lambdas-val ctx)))
                          (if (null? lambdas)
                              (reverse acc-assembly)
                              (begin
                                (codegen-context-clear-lambdas! ctx)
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
                                                    (_ (codegen-context-set-parent-cell-val! ctx parent-cell))
                                                    (raw-lir-with-meta (with-exception-handler
                                                                (lambda (e)
                                                                  (display "ERROR compiling lambda: " (current-error-port))
                                                                  (write entry (current-error-port))
                                                                  (newline (current-error-port))
                                                                  (raise e))
                                                                (lambda () (thunk))))
                                                    (raw-lir (strip-join-point-meta raw-lir-with-meta debug-proc-labels-box))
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
                                                    (_ (when (not (integer? (caddr entry)))
                                                         (let* ((proc-name (extract-dwarf-name dbg))
                                                                (loc-info (extract-dwarf-loc dbg))
                                                                (file-id (if loc-info (get-file-id (car loc-info) ctx) 1))
                                                                (line (if loc-info (cadr loc-info) 1))
                                                                (params (if (list? parameter-vars) parameter-vars '())))
                                                           (set-car! subprograms-box
                                                                     (cons (list proc-name file-id line lbl (string->symbol (string-append ".Lend_" (symbol->string lbl))) params is-rest?)
                                                                           (car subprograms-box))))))
                                                    (lambda-lir (lower-symbolic-lir raw-lir init-si parent-lowered-mappings-box global-lowered-mappings-box captured-vars parameter-vars variable-unboxed? reserved-callee-regs))
                                                    (lambda-assembly (lir->assembly lambda-lir ctx)))
                                               (loop (cdr l)
                                                     (let push-loop ((insns lambda-assembly) (in-acc acc))
                                                       (if (null? insns)
                                                           in-acc
                                                           (push-loop (cdr insns) (cons (car insns) in-acc))))))))))
                                  (compile-all-lambdas new-acc))))))))
            (let* ((lambdas-asm (append main-joins-assembly (compile-all-lambdas '())))
                   (wrapper-lir (emit-c-export-wrappers-lir ctx))
                   (wrapper-asm (if (null? wrapper-lir) '() (lir->assembly wrapper-lir ctx)))
                   (all-lambdas-assembly (append lambdas-asm wrapper-asm))
                   (res (cond
                          ((eq? opt-emit-obj 'jit)
                           ;; In-Memory JIT Execution Backend
                           (jit-execute-from-codegen ctx main-word-count main-assembly all-lambdas-assembly
                                                     (car debug-proc-labels-box) (car subprograms-box)))
                          ((eq? opt-emit-obj 'jit-module)
                           ;; In-Memory JIT Module Builder (returns (list text-bv rodata-bv data-bv sym-specs all-relocs))
                           (jit-build-module-from-codegen ctx main-word-count main-assembly all-lambdas-assembly
                                                          (car debug-proc-labels-box) (car subprograms-box)))
                          ((eq? opt-emit-obj 'jit-ir)
                           ;; Return lowered assembly and codegen context so ELF/x86-64 binary encoding can run lock-free
                           (list ctx main-word-count main-assembly all-lambdas-assembly
                                 (car debug-proc-labels-box) (car subprograms-box)))
                          (opt-emit-obj
                           ;; Native ELF64 Relocatable Object (.o) Backend
                           (emit-elf64-from-codegen opt-emit-obj ctx main-word-count main-assembly all-lambdas-assembly
                                                    (car debug-proc-labels-box) (car subprograms-box) opt-source-file))
                          (else
                           ;; Standard AT&T Assembly Text (.s) Backend
                           (begin
                    ;; 3. Emit main .text section
                    (reset-emitted-dwarf-files!)

                    (if opt-mod-prefix
                        (display (string-append ".globl scheme_module_init__" (symbol->string opt-mod-prefix) "\n") port)
                        (begin
                          (display ".globl scheme_entry\n" port)
                          (display ".globl scheme_stackmaps\n" port)
                          (display ".globl scheme_closure_maps\n" port)))
                    (display ".section .text\n" port)
                    (when (not opt-mod-prefix)
                      (display ".Lscheme16_text_start:\n" port))
                    (let* ((files (codegen-context-files-val ctx))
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
                    (if opt-mod-prefix
                        (display (string-append "    .type scheme_module_init__" (symbol->string opt-mod-prefix) ", @function\n") port)
                        (display "    .type scheme_entry, @function\n" port))

                    ;; Write main procedure entry, frame setup, body, and epilogue
                    (emit-instructions (build-scheme-entry-assembly main-word-count main-assembly ctx) port)

                    ;; Print all procedures assembly
                    (emit-instructions all-lambdas-assembly port)

                    ;; 4. Emit runtime tables, stackmaps, closure maps, symbols, globals, literals, debug symbols
                    (emit-runtime-tables-and-literals ctx (car debug-proc-labels-box) port)

                    ;; 5. Emit DWARF 5 debug sections (.debug_abbrev, .debug_info, .debug_line)
                    (emit-dwarf5-sections ctx opt-source-file (car subprograms-box) port)

                    ;; 6. Emit non-executable stack marker
                    (display ".section .note.GNU-stack,\"\",@progbits\n" port))))))

              ;; 6. Write debug AST/Env S-expression metadata
              (when opt-write-metadata
                (let ((out (open-output-file "build/ast-envs.scm")))
                  (when out
                    (write (list 'ast ast) out)
                    (newline out)
                    (write (list 'environments (codegen-context-closure-metadata-val ctx)) out)
                    (newline out)
                    (close-port out))))
              res))))))))


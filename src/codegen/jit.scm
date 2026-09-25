;;; In-Memory JIT Compilation & Evaluation Engine (jit-eval / jit-compile-and-run)
;;; Compiles Scheme expressions or ASTs directly to native x86-64 machine code in memory
;;; and executes them via the C runtime's mmap/mprotect loader without touching disk or invoking ld.

(define-library (codegen jit)
  (export jit-compile-and-run
          jit-compile-expr
          jit-run-module
          jit-eval)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (scheme time)
          (scheme16 compat)
          (scheme16 context)
          (scheme16 library)
          (scheme16 ast-utils)
          (macro)
          (parse)
          (desugar)
          (simplify)
          (pass-manager)
          (analysis)
          (closure)
          (anf)
          (codegen)
          (srfi 69))
  (begin
    (cond-expand
      (gauche
       (define (void) #f)
       (define (make-mutex) #f)
       (define (mutex-lock! m) #f)
       (define (mutex-unlock! m) #f))
      (else
       (define (make-mutex) (sys-mutex-make))
       (define (mutex-lock! m) (sys-mutex-lock! m))
       (define (mutex-unlock! m) (sys-mutex-unlock! m))))

    (define jit-compiler-mutex (make-mutex))
    (define jit-expanded-lib-cache-box (cons '() '()))
    (define jit-shared-hygiene-table (make-hash-table eq?))
    (define jit-shared-hygiene-counter-box (cons 0 '()))

    (define (copy-sexp x)
      (if (pair? x)
          (cons (copy-sexp (car x)) (copy-sexp (cdr x)))
          (if (vector? x)
              (list->vector (map copy-sexp (vector->list x)))
              x)))

    (define (collect-quoted-number-symbols x acc)
      (cond
        ((pair? x) (collect-quoted-number-symbols (car x) (collect-quoted-number-symbols (cdr x) acc)))
        ((vector? x)
         (let loop ((i 0) (n (vector-length x)) (a acc))
           (if (>= i n)
               a
               (loop (+ i 1) n (collect-quoted-number-symbols (vector-ref x i) a)))))
        ((number? x)
         (cond
           ((and (integer? x) (exact? x))
            (if (and (>= x -576460752303423488) (<= x 576460752303423487))
                acc
                (cons 'lib_scheme_base_string->number acc)))
           ((real? x) acc)
           ((complex? x) (cons 'lib_scheme_base_make-rectangular acc))
           (else acc)))
        (else acc)))

    (define (collect-sexp-symbols x acc)
      (cond
        ((symbol? x) (cons x acc))
        ((pair? x)
         (if (eq? (car x) 'quote)
             (collect-quoted-number-symbols (cdr x) acc)
             (collect-sexp-symbols (car x) (collect-sexp-symbols (cdr x) acc))))
        ((vector? x)
         (let loop ((i 0) (n (vector-length x)) (a acc))
           (if (>= i n)
               a
               (loop (+ i 1) n (collect-sexp-symbols (vector-ref x i) a)))))
        ((number? x)
         (cond
           ((and (integer? x) (exact? x))
            (if (and (>= x -576460752303423488) (<= x 576460752303423487))
                acc
                (cons 'lib_scheme_base_string->number acc)))
           ((real? x) acc)
           ((complex? x) (cons 'lib_scheme_base_make-rectangular acc))
           (else acc)))
        (else acc)))

    (define (extract-proc-define-name f)
      (if (and (pair? f) (eq? (car f) 'define) (pair? (cdr f)))
          (let ((target (cadr f)))
            (cond
              ((and (pair? target) (symbol? (car target)))
               (car target))
              ((symbol? target)
               target)
              (else #f)))
          #f))

    (define (ignorable-jit-lib-form? f)
      (or (equal? f '(void))
          (and (pair? f) (eq? (car f) '%register-bignum-handler!))))

    (define (build-lib-cache-entry prog-imports compiled-bodies)
      (reset-macro-env!)
      (let* ((expanded-lib-forms (splice-begins (map macro-expand compiled-bodies)))
             (macro-env-snapshot (get-macro-env))
             (proc-deps-ht (make-hash-table eq?))
             (non-proc-syms-box (cons '() '())))
        (for-each
         (lambda (f)
           (let ((pname (extract-proc-define-name f)))
             (if pname
                 (let ((deps (collect-sexp-symbols (cddr f) '()))
                       (prev (hash-table-ref/default proc-deps-ht pname '())))
                   (hash-table-set! proc-deps-ht pname (append deps prev)))
                 (if (not (ignorable-jit-lib-form? f))
                     (set-car! non-proc-syms-box
                               (collect-sexp-symbols f (car non-proc-syms-box)))
                     #f))))
         expanded-lib-forms)
        (list prog-imports expanded-lib-forms proc-deps-ht (car non-proc-syms-box) macro-env-snapshot)))

    (define (check-prog-uses-output proc-deps-ht expanded-prog-forms)
      (let ((visited (make-hash-table eq?)))
        (let bfs ((wl (collect-sexp-symbols expanded-prog-forms '())))
          (if (null? wl)
              #f
              (let ((sym (car wl))
                    (rest (cdr wl)))
                (cond
                  ((memq sym '(lib_scheme_base_current-output-port
                               lib_scheme_base_current-error-port
                               lib_scheme_base_write-char-to-port
                               lib_scheme_base_write-u8
                               lib_scheme_base_flush-output-port))
                   #t)
                  ((hash-table-ref/default visited sym #f)
                   (bfs rest))
                  (else
                   (hash-table-set! visited sym #t)
                   (let ((deps (hash-table-ref/default proc-deps-ht sym '())))
                     (bfs (if (null? deps) rest (append deps rest)))))))))))

    (define (prune-unused-lib-defs expanded-lib-forms proc-deps-ht non-proc-syms expanded-prog-forms uses-output?)
      (let ((reachable-ht (make-hash-table eq?))
            (initial-work (collect-sexp-symbols expanded-prog-forms
                                                (if uses-output?
                                                    (append '(lib_scheme_base_flush-output-port
                                                              lib_scheme_base_current-output-port
                                                              lib_scheme_base_current-error-port)
                                                            non-proc-syms)
                                                    non-proc-syms))))
        (let bfs ((worklist initial-work))
          (if (null? worklist)
              #t
              (let ((sym (car worklist))
                    (rest (cdr worklist)))
                (if (hash-table-ref/default reachable-ht sym #f)
                    (bfs rest)
                    (begin
                      (hash-table-set! reachable-ht sym #t)
                      (let ((deps (hash-table-ref/default proc-deps-ht sym '())))
                        (bfs (if (null? deps) rest (append deps rest)))))))))
        (let filter-loop ((forms expanded-lib-forms) (acc '()))
          (if (null? forms)
              (reverse acc)
              (let* ((f (car forms))
                     (pname (extract-proc-define-name f)))
                (if pname
                    (if (hash-table-ref/default reachable-ht pname #f)
                        (filter-loop (cdr forms) (cons (copy-sexp f) acc))
                        (filter-loop (cdr forms) acc))
                    (if (ignorable-jit-lib-form? f)
                        (filter-loop (cdr forms) acc)
                        (filter-loop (cdr forms) (cons (copy-sexp f) acc)))))))))

    (define (splice-begins forms)
      (letrec ((loop (lambda (lst acc)
                       (if (null? lst)
                           acc
                           (let ((form (car lst)))
                             (if (and (pair? form) (eq? (car form) 'begin))
                                 (loop (cdr lst) (loop (cdr form) acc))
                                 (loop (cdr lst) (cons form acc))))))))
        (reverse (loop forms '()))))

    (define (bundle-forms->program forms return-last? uses-output?)
      (letrec ((collect-defs
                (lambda (lst bindings-acc body-acc)
                  (if (null? lst)
                      (cons (reverse bindings-acc) (reverse body-acc))
                      (let ((form (car lst)))
                        (if (and (pair? form) (eq? (car form) 'define))
                            (let ((target (cadr form)))
                                (if (pair? target)
                                  (let* ((name (car target))
                                         (args (cdr target))
                                         (body-exprs-def (cddr form))
                                         (lam `(lambda ,args ,@body-exprs-def))
                                         (b (list name lam)))
                                    (collect-defs (cdr lst)
                                                  (cons b bindings-acc)
                                                  body-acc))
                                  (let ((name target)
                                        (val (caddr form)))
                                    (if (and (pair? val) (memq (car val) '(lambda lambda-rest)))
                                        (let ((b (list name val)))
                                          (collect-defs (cdr lst)
                                                        (cons b bindings-acc)
                                                        body-acc))
                                        (let ((b (list name '(void)))
                                              (set-expr `(set! ,name ,val)))
                                          (collect-defs (cdr lst)
                                                        (cons b bindings-acc)
                                                        (cons set-expr body-acc)))))))
                            (collect-defs (cdr lst)
                                          bindings-acc
                                          (cons form body-acc))))))))
        (let* ((res (collect-defs forms '() '()))
               (bindings (car res))
               (body-exprs (cdr res)))
          `(Program ,bindings
                    ,(if return-last?
                         (if (null? body-exprs)
                             '(void)
                             (if uses-output?
                                 (let loop ((lst body-exprs) (acc '()))
                                   (if (null? (cdr lst))
                                       (let ((last-expr (car lst)))
                                         `(begin
                                            ,@(reverse acc)
                                            (let ((__jit_res ,last-expr))
                                              (lib_scheme_base_flush-output-port (lib_scheme_base_current-output-port))
                                              (lib_scheme_base_flush-output-port (lib_scheme_base_current-error-port))
                                              __jit_res)))
                                       (loop (cdr lst) (cons (car lst) acc))))
                                 `(begin ,@body-exprs)))
                         (if uses-output?
                             `(begin
                                ,@body-exprs
                                (lib_scheme_base_flush-output-port (lib_scheme_base_current-output-port))
                                (lib_scheme_base_flush-output-port (lib_scheme_base_current-error-port))
                                (void))
                             `(begin ,@body-exprs (void))))))))

    (define (jit-compile-and-run ast . opt-source-file)
      (let ((src (if (null? opt-source-file) "<jit>" (car opt-source-file))))
        (codegen ast (current-output-port) #f src 'jit)))

    (define (jit-compile-expr expr)
      (mutex-lock! jit-compiler-mutex)
      (let ((ctx (make-compiler-context)))
        (set-compiler-context-hygiene-table! ctx jit-shared-hygiene-table)
        (set-compiler-context-hygiene-counter! ctx (car jit-shared-hygiene-counter-box))
        (let* ((jit-ir
                (with-compiler-context
                 ctx
                 (lambda ()
                   (let* ((start-jiffy (current-jiffy))
                          (raw-forms (if (and (pair? expr) (eq? (car expr) 'begin))
                                         (cdr expr)
                                         (list expr)))
                          (forms (if (memq '__jit_compile_start_jiffy (collect-sexp-symbols raw-forms '()))
                                     (cons `(define __jit_compile_start_jiffy ,start-jiffy) raw-forms)
                                     raw-forms))
                          (prog-forms (cons '(import (scheme base)) forms))
                          (split (bundle-program-forms-split prog-forms "." '("src" "../src" "tests" "../tests" ".") '()))
                          (compiled-bodies (car split))
                          (renamed-prog (cadr split))
                          (prog-imports (caddr split))
                          (cached-entry (assoc prog-imports (car jit-expanded-lib-cache-box)))
                          (lib-entry (if cached-entry
                                         cached-entry
                                         (let ((new-e (build-lib-cache-entry prog-imports compiled-bodies)))
                                           (set-car! jit-expanded-lib-cache-box
                                                     (cons new-e (car jit-expanded-lib-cache-box)))
                                           new-e)))
                          (expanded-lib-forms (list-ref lib-entry 1))
                          (proc-deps-ht (list-ref lib-entry 2))
                          (non-proc-syms (list-ref lib-entry 3))
                          (macro-env-snap (list-ref lib-entry 4))
                          (_ (set-macro-env! macro-env-snap))
                          (expanded-prog-forms (splice-begins (map macro-expand renamed-prog)))
                          (uses-output? (check-prog-uses-output proc-deps-ht expanded-prog-forms))
                          (pruned-lib-forms (prune-unused-lib-defs expanded-lib-forms proc-deps-ht non-proc-syms expanded-prog-forms uses-output?))
                          (expanded-forms (append pruned-lib-forms expanded-prog-forms))
                          (program-expr (bundle-forms->program expanded-forms #t uses-output?))
                          (parsed (desugar-ast (parse program-expr "<jit-eval>")))
                          (alphatized (alpha-convert parsed '()))
                          (optimized (optimize-ast alphatized))
                          (anf-ast (ast->anf optimized))
                          (analyzed (analyze-ast anf-ast))
                          (ast (closure-convert analyzed)))
                     (codegen ast (current-output-port) #f "<jit-eval>" 'jit-ir)))))
               (mod (jit-build-module-from-codegen
                     (list-ref jit-ir 0)
                     (list-ref jit-ir 1)
                     (list-ref jit-ir 2)
                     (list-ref jit-ir 3)
                     (list-ref jit-ir 4)
                     (list-ref jit-ir 5))))
          (clear-symbol-lineage!)
          (set-car! jit-shared-hygiene-counter-box (compiler-context-hygiene-counter ctx))
          (mutex-unlock! jit-compiler-mutex)
          mod)))

    (define (jit-run-module mod)
      (let ((text-bv (list-ref mod 0))
            (rodata-bv (list-ref mod 1))
            (data-bv (list-ref mod 2))
            (sym-specs (list-ref mod 3))
            (all-relocs (list-ref mod 4)))
        (%jit-execute-module text-bv rodata-bv data-bv sym-specs all-relocs)))

    (define (jit-eval expr)
      (let ((mod (jit-compile-expr expr)))
        (jit-run-module mod)))))

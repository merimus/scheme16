(import (scheme base)
        (scheme read)
        (scheme write)
        (scheme file)
        (scheme cxr)
        (scheme16 library)
        (scheme16 context)
        (scheme16 ast-utils)
        (macro)
        (parse)
        (desugar)
        (simplify)
        (contify)
        (box-convert)
        (pass-manager)
        (analysis)
        (closure)
        (anf)
        (codegen)
        (scheme16 compat)
        (scheme16 constants)
        (scheme16 stats)
        (srfi 69)
        (scheme inexact)
        (scheme process-context))

(cond-expand
  (gauche
   (define (collect-garbage) #f))
  (else))

(define (void) #f)

(define (write-char-compat code port)
  (write-char (integer->char code) port))

(define (exact-int? x)
  (and (integer? x)
       (not (flonum? x))))

(define (write-sexpr val port)
  (cond
    ((null? val)
     (write-char #\( port)
     (write-char #\) port))
    ((pair? val)
     (write-char #\( port)
     (write-sexpr (car val) port)
     (letrec ((loop (lambda (lst)
                      (cond
                        ((null? lst)
                         (write-char #\) port))
                        ((pair? lst)
                         (write-char #\space port)
                         (write-sexpr (car lst) port)
                         (loop (cdr lst)))
                        (else
                         (write-char #\space port)
                         (write-char #\. port)
                         (write-char #\space port)
                         (write-sexpr lst port)
                         (write-char #\) port))))))
       (loop (cdr val))))
    ((string? val)
     (write-char #\" port)
     (let ((len (string-length val)))
       (letrec ((loop (lambda (i)
                        (if (< i len)
                            (let ((c (string-ref-int val i)))
                              (cond
                                ((= c 10)
                                 (write-char #\\ port)
                                 (write-char #\n port))
                                ((= c 34)
                                 (write-char #\\ port)
                                 (write-char #\" port))
                                ((= c 92)
                                 (write-char #\\ port)
                                 (write-char #\\ port))
                                (else
                                 (write-char (integer->char c) port)))
                              (loop (+ i 1)))
                            #f))))
         (loop 0)))
     (write-char #\" port))
    ((symbol? val)
     (write-string (symbol->string val) port))
    ((exact-int? val)
     (write-string (number->string val) port))
    ((flonum? val)
     (write-string (flonum->string val) port))
    ((boolean? val)
     (if val
         (begin (write-char #\# port) (write-char #\t port))
         (begin (write-char #\# port) (write-char #\f port))))))

(define (write-debug-file filename val)
  (let ((out (open-output-file filename)))
    (if out
        (begin
          (write-sexpr val out)
          (close-port out))
        (void))))

;; Convert bundled top-level forms (defines and expressions) into a single Program form
(define (bundle-forms->program forms . opt-return-last)
  (let ((return-last? (and (pair? opt-return-last) (car opt-return-last))))
    (letrec ((collect-defs
              (lambda (lst bindings-acc body-acc)
                (if (null? lst)
                    (cons (reverse bindings-acc) (reverse body-acc))
                    (let ((form (car lst)))
                      (if (and (pair? form) (eq? (car form) 'define))
                          (let ((target (cadr form))
                                (form-loc (lookup-source-loc form)))
                            (if (pair? target)
                                (let* ((name (car target))
                                       (args (cdr target))
                                       (body-exprs-def (cddr form))
                                       (lam `(lambda ,args ,@body-exprs-def))
                                       (b (list name lam)))
                                  (if form-loc
                                      (begin
                                        (record-source-loc! lam form-loc)
                                        (record-source-loc! b form-loc)))
                                  (collect-defs (cdr lst)
                                                (cons b bindings-acc)
                                                body-acc))
                                (let ((name target)
                                      (val (caddr form)))
                                  (if (and (pair? val) (memq (car val) '(lambda lambda-rest)))
                                      (let ((b (list name val)))
                                        (if form-loc (record-source-loc! b form-loc))
                                        (collect-defs (cdr lst)
                                                      (cons b bindings-acc)
                                                      body-acc))
                                      (let ((b (list name '(void)))
                                            (set-expr `(set! ,name ,val)))
                                        (if form-loc
                                            (begin
                                              (record-source-loc! b form-loc)
                                              (record-source-loc! set-expr form-loc)))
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
                           (let loop ((lst body-exprs) (acc '()))
                             (if (null? (cdr lst))
                                 (let ((last-expr (car lst)))
                                   `(begin
                                      ,@(reverse acc)
                                      (let ((__stdin_res ,last-expr))
                                        (lib_scheme_base_flush-output-port (lib_scheme_base_current-output-port))
                                        (lib_scheme_base_flush-output-port (lib_scheme_base_current-error-port))
                                        __stdin_res)))
                                 (loop (cdr lst) (cons (car lst) acc)))))
                       `(begin
                          ,@body-exprs
                          (lib_scheme_base_flush-output-port (lib_scheme_base_current-output-port))
                          (lib_scheme_base_flush-output-port (lib_scheme_base_current-error-port))
                          (void))))))))

(define (splice-begins forms)
  (letrec ((loop (lambda (lst acc)
                   (if (null? lst)
                       acc
                       (let ((form (car lst)))
                         (if (and (pair? form) (eq? (car form) 'begin))
                             (loop (cdr lst) (loop (cdr form) acc))
                             (loop (cdr lst) (cons form acc))))))))
    (reverse (loop forms '()))))

(define (extract-proc-define-name f)
  (if (and (pair? f) (eq? (car f) 'define) (pair? (cdr f)))
      (let ((target (cadr f)))
        (cond
          ((and (pair? target) (symbol? (car target)))
           (car target))
          ((and (symbol? target)
                (pair? (cddr f))
                (pair? (caddr f))
                (memq (caaddr f) '(lambda lambda-rest)))
           target)
          (else #f)))
      #f))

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

;; Demand-driven library macro expansion and reachability pruning:
;; 1. Expands library syntax definitions (`define-syntax`, `define-record-type`) and
;;    non-procedure value definitions immediately so `macro-env` is populated.
;; 2. Defers macro-expanding library procedure definitions (`raw-proc-ht`) until they
;;    are proven reachable from the macro-expanded user program (`renamed-prog`).
;; 3. Returns the pruned topological sequence of expanded library forms followed by
;;    the expanded user program forms.
(define (expand-and-prune-bundled-program split)
  (let* ((compiled-bodies (car split))
         (renamed-prog (cadr split))
         (flat-lib-forms (splice-begins compiled-bodies))
         (raw-proc-ht (make-hash-table eq?))
         (expanded-proc-ht (make-hash-table eq?))
         (proc-deps-ht (make-hash-table eq?))
         (ordered-items-box (cons '() '()))
         (initial-work-box
          (cons '(lib_scheme_base_flush-output-port
                  lib_scheme_base_current-output-port
                  lib_scheme_base_current-error-port)
                '())))
    (for-each
     (lambda (f)
       (let ((pname (extract-proc-define-name f)))
         (if pname
             (begin
               (hash-table-set! raw-proc-ht pname
                                (append (hash-table-ref/default raw-proc-ht pname '())
                                        (list f)))
               (set-car! ordered-items-box
                         (cons (cons 'proc pname) (car ordered-items-box))))
             (let ((exp-list (splice-begins (list (macro-expand f)))))
               (for-each
                (lambda (ef)
                  (if (equal? ef '(void))
                      #f
                      (let ((epname (extract-proc-define-name ef)))
                        (if epname
                            (begin
                              (hash-table-set! expanded-proc-ht epname
                                               (append (hash-table-ref/default expanded-proc-ht epname '())
                                                       (list ef)))
                              (hash-table-set! proc-deps-ht epname
                                               (collect-sexp-symbols (cddr ef)
                                                                     (hash-table-ref/default proc-deps-ht epname '())))
                              (set-car! ordered-items-box
                                        (cons (cons 'proc epname) (car ordered-items-box))))
                            (begin
                              (set-car! ordered-items-box
                                        (cons (cons 'live ef) (car ordered-items-box)))
                              (set-car! initial-work-box
                                        (collect-sexp-symbols ef (car initial-work-box))))))))
                exp-list)))))
     flat-lib-forms)
    (let* ((lib-macro-env (get-macro-env))
           (expanded-prog-forms (splice-begins (map macro-expand renamed-prog)))
           (reachable-ht (make-hash-table eq?))
           (worklist (collect-sexp-symbols expanded-prog-forms (car initial-work-box))))
      (set-macro-env! lib-macro-env)
      (let bfs ((wl worklist))
        (if (null? wl)
            #t
            (let ((sym (car wl))
                  (rest (cdr wl)))
              (if (hash-table-ref/default reachable-ht sym #f)
                  (bfs rest)
                  (begin
                    (hash-table-set! reachable-ht sym #t)
                    (let ((raw-forms (hash-table-ref/default raw-proc-ht sym #f)))
                      (when raw-forms
                        (hash-table-set! raw-proc-ht sym #f)
                        (let ((exp-forms (splice-begins (map macro-expand raw-forms))))
                          (hash-table-set! expanded-proc-ht sym
                                           (append (hash-table-ref/default expanded-proc-ht sym '())
                                                   exp-forms))
                          (hash-table-set! proc-deps-ht sym
                                           (collect-sexp-symbols exp-forms
                                                                 (hash-table-ref/default proc-deps-ht sym '()))))))
                    (let ((deps (hash-table-ref/default proc-deps-ht sym '())))
                      (bfs (if (null? deps) rest (append deps rest)))))))))
      (let ((emitted-ht (make-hash-table eq?)))
        (let emit-loop ((items (reverse (car ordered-items-box))) (acc '()))
          (if (null? items)
              (append (reverse acc) expanded-prog-forms)
              (let ((item (car items)))
                (if (eq? (car item) 'live)
                    (emit-loop (cdr items) (cons (cdr item) acc))
                    (let ((pname (cdr item)))
                      (if (and (hash-table-ref/default reachable-ht pname #f)
                               (not (hash-table-ref/default emitted-ht pname #f)))
                          (begin
                            (hash-table-set! emitted-ht pname #t)
                            (let ((pforms (hash-table-ref/default expanded-proc-ht pname '())))
                              (emit-loop (cdr items) (append (reverse pforms) acc))))
                          (emit-loop (cdr items) acc)))))))))))

(define (main args)
  (with-compiler-context
   (make-compiler-context)
   (lambda ()
     (reset-macro-env!)
     (letrec ((parse-options (lambda (lst stats? dump-ast? emit-obj files)
                            (cond
                              ((null? lst)
                               (values stats? dump-ast? emit-obj (reverse files)))
                              ((string=? (car lst) "--stats")
                               (parse-options (cdr lst) #t dump-ast? emit-obj files))
                              ((string=? (car lst) "--dump-ast")
                               (parse-options (cdr lst) stats? #t emit-obj files))
                              ((string=? (car lst) "--profile")
                               (parse-options (cdr lst) stats? dump-ast? emit-obj files))
                              ((string=? (car lst) "--jit")
                               (parse-options (cdr lst) stats? dump-ast? 'jit files))
                              ((and (string=? (car lst) "--emit-obj") (pair? (cdr lst)))
                               (parse-options (cddr lst) stats? dump-ast? (cadr lst) files))
                              (else
                               (parse-options (cdr lst) stats? dump-ast? emit-obj (cons (car lst) files)))))))
    (call-with-values
      (lambda ()
        (let ((env-dump (get-environment-variable "SCHEME16_DUMP_AST")))
          (parse-options (cdr args)
                         #f
                         (and env-dump (not (string=? env-dump "")) (not (string=? env-dump "0")))
                         #f
                         '())))
      (lambda (stats? dump-ast-opt? emit-obj files)
        (let ((dump-ast? (and dump-ast-opt? (not (eq? emit-obj 'jit)))))
          (when stats?
            (stats-enabled-set! #t)
            (stats-reset!))
          (if (null? files)
              (let* ((stdin-forms (list (read)))
                     (prog-forms (cons '(import (scheme base)) stdin-forms))
                     (split (bundle-program-forms-split prog-forms "." '("src" "tests" ".")))
                     (expanded-forms (expand-and-prune-bundled-program split))
                     (program-expr (bundle-forms->program expanded-forms #t))
                     (parsed (desugar-ast (parse program-expr "<stdin>")))
                     (alphatized (alpha-convert parsed '()))
                     (optimized (optimize-ast alphatized))
                     (anf-ast (ast->anf optimized))
                     (analyzed (analyze-ast anf-ast))
                     (ast (closure-convert analyzed)))
                (codegen ast (current-output-port) dump-ast? "<stdin>" emit-obj)
                (void))
              ;; Whole-Program Library Bundling Compilation
              (begin
                (let ((entry-file (car files)))
                (let ((split (stats-time-pass "Pass 1: bundle-program" (lambda () (bundle-program-split entry-file '("src" "tests" "."))))))
                  (let ((expanded-forms (stats-time-pass "Pass 2: macro-expand" (lambda () (expand-and-prune-bundled-program split)))))
                      (let ((program-expr (bundle-forms->program expanded-forms)))
                        (when dump-ast?
                          (write-debug-file "build/expanded.scm" program-expr))
                        (let ((parsed (stats-time-pass "Pass 3: parse & desugar" (lambda () (desugar-ast (parse program-expr entry-file))))))
                          (when dump-ast?
                            (write-debug-file "build/parsed-ast.scm" parsed))
                          (let* ((alphatized (stats-time-pass "Pass 4: alpha-convert" (lambda () (alpha-convert parsed '()))))
                                 (_ (when dump-ast? (write-debug-file "build/parsed-ast-alphatized.scm" alphatized)))
                                 (optimized (optimize-ast alphatized))
                                 (_ (when dump-ast? (write-debug-file "build/ast-optimized.scm" optimized)))
                                 (anf-ast (stats-time-pass "Pass 6: ast->anf" (lambda () (ast->anf optimized))))
                                 (_ (when dump-ast? (write-debug-file "build/ast-4-anf.scm" anf-ast)))
                                 (analyzed (stats-time-pass "Pass 7: analyze-ast" (lambda () (analyze-ast anf-ast))))
                                 (_ (when dump-ast? (write-debug-file "build/ast-5-analyzed.scm" analyzed)))
                                 (ast (stats-time-pass "Pass 8: closure-convert" (lambda () (closure-convert analyzed)))))
                            (when dump-ast?
                              (write-debug-file "build/ast.scm" ast))
                            (stats-time-pass "Pass 9: codegen" (lambda () (codegen ast (current-output-port) dump-ast? entry-file emit-obj)))
                            (void)))))))))
           (when stats?
             (stats-dump)))))))))

(begin
  (collect-garbage)
  (main (command-line)))

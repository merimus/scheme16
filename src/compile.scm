(import (scheme base)
        (scheme read)
        (scheme write)
        (scheme file)
        (scheme cxr)
        (scheme16 library)
        (scheme16 context)
        (scheme16 ast-utils)
        (scheme16 preemption-check)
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
        (codegen jit)
        (scheme16 compat)
        (scheme16 constants)
        (scheme16 stats)
        (srfi 69)
        (scheme inexact)
        (scheme process-context))

(cond-expand
  (gauche
   (define (collect-garbage) #f)
   (define (void) #f)
   (define (stdin-isatty?) #f)
   (define (repl-read-line) (read-line))
   (define (repl-print-value val)
     (write val)
     (newline)
     (flush-output-port (current-output-port))))
  (else
   (define (stdin-isatty?)
     (not (= (%foreign-call "isatty" '(int) 'int 0) 0)))
   (define repl-one-byte-bv (make-bytevector 1 0))
   (define (repl-read-line)
     (let loop ((acc '()))
       (let ((n (sys-read 0 repl-one-byte-bv 0 1)))
         (cond
           ((<= n 0)
            (if (null? acc)
                (eof-object)
                (list->string (reverse acc))))
           (else
            (let ((b (bytevector-u8-ref repl-one-byte-bv 0)))
              (if (= b 10)
                  (list->string (reverse acc))
                  (loop (cons (integer->char b) acc)))))))))
   (define (repl-print-value val)
     (when (not (eq? val (void)))
       (%foreign-call "print_value" '(scheme-val) 'void val)
       (newline)
       (flush-output-port (current-output-port))))))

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
         (begin (write-char #\# port) (write-char #\f port))))
    ((vector? val)
     (write-char #\# port)
     (write-sexpr (vector->list val) port))
    ((char? val)
     (let ((c (char->integer val)))
       (write-char #\# port)
       (write-char #\\ port)
       (cond
         ((= c 32) (write-string "space" port))
         ((= c 10) (write-string "newline" port))
         ((= c 9)  (write-string "tab" port))
         ((= c 13) (write-string "return" port))
         (else (write-char val port)))))))

(define (write-debug-file filename val)
  (let ((out (open-output-file filename)))
    (if out
        (begin
          (write-sexpr val out)
          (close-port out))
        (void))))

;; Convert bundled top-level forms (defines and expressions) into a single Program form
(define (bundle-forms->program forms . opt-args)
  (let ((return-last? (and (pair? opt-args) (car opt-args)))
        (no-flush? (and (pair? opt-args) (pair? (cdr opt-args)) (cadr opt-args))))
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
                  ,(cond
                     (return-last?
                      (if (null? body-exprs)
                          '(void)
                          (let loop ((lst body-exprs) (acc '()))
                            (if (null? (cdr lst))
                                (let ((last-expr (car lst)))
                                  `(begin
                                     ,@(reverse acc)
                                     ,(if no-flush?
                                          last-expr
                                          `(let ((__stdin_res ,last-expr))
                                             (lib_scheme_base_flush-output-port (lib_scheme_base_current-output-port))
                                             (lib_scheme_base_flush-output-port (lib_scheme_base_current-error-port))
                                             __stdin_res))))
                                (loop (cdr lst) (cons (car lst) acc))))))
                     (no-flush?
                      `(begin
                         ,@body-exprs
                         (void)))
                     (else
                      `(begin
                         ,@body-exprs
                         (lib_scheme_base_flush-output-port (lib_scheme_base_current-output-port))
                         (lib_scheme_base_flush-output-port (lib_scheme_base_current-error-port))
                         (void)))))))))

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
(define (expand-and-prune-bundled-program split . opt-is-lib)
  (let* ((is-lib? (and (pair? opt-is-lib) (car opt-is-lib)))
         (compiled-bodies (car split))
         (renamed-prog (cadr split))
         (flat-lib-forms (splice-begins compiled-bodies))
         (raw-proc-ht (make-hash-table eq?))
         (expanded-proc-ht (make-hash-table eq?))
         (proc-deps-ht (make-hash-table eq?))
         (ordered-items-box (cons '() '()))
         (initial-work-box
          (if is-lib?
              (cons '() '())
              (cons '(lib_scheme_base_flush-output-port
                      lib_scheme_base_current-output-port
                      lib_scheme_base_current-error-port)
                    '()))))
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
                                        (cons (cons 'proc epname) (car ordered-items-box)))
                              (when (and (pair? f) (eq? (car f) 'define-c-export))
                                (set-car! initial-work-box (cons epname (car initial-work-box)))))
                            (begin
                              (set-car! ordered-items-box
                                        (cons (cons 'live ef) (car ordered-items-box)))
                              (set-car! initial-work-box
                                        (collect-sexp-symbols ef (car initial-work-box))))))))
                exp-list)))))
     flat-lib-forms)
    (let* ((expanded-prog-raw
            (let loop ((rem (splice-begins renamed-prog)) (acc '()))
              (if (null? rem)
                  (reverse acc)
                  (let ((ef (macro-expand (car rem))))
                    (if (equal? ef '(void))
                        (loop (cdr rem) acc)
                        (loop (cdr rem) (cons ef acc)))))))
           (lib-macro-env (get-macro-env))
           (expanded-prog-forms (splice-begins expanded-prog-raw))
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

(define default-stdlib-interface-names
  '("scheme_base.s16i"
    "scheme_write.s16i"
    "scheme_char.s16i"
    "scheme_cxr.s16i"
    "scheme_inexact.s16i"
    "scheme_process_context.s16i"
    "scheme_time.s16i"
    "scheme_case_lambda.s16i"
    "scheme_lazy.s16i"
    "scheme_thread.s16i"
    "scheme_match.s16i"
    "srfi_1.s16i"
    "scheme_complex.s16i"
    "srfi_69.s16i"
    "scheme16_context.s16i"
    "scheme16_ast_utils.s16i"
    "scheme_read.s16i"
    "scheme_file.s16i"
    "scheme16_compat.s16i"
    "srfi_143.s16i"))

(define (resolve-stdlib-dir)
  (let ((env-dir (get-environment-variable "SCHEME16_STDLIB_DIR")))
    (cond
      ((and env-dir (not (string=? env-dir ""))) env-dir)
      ((file-exists? "build/stdlib/scheme_base.s16i") "build/stdlib")
      ((file-exists? "../build/stdlib/scheme_base.s16i") "../build/stdlib")
      (else "build/stdlib"))))

(define (collect-existing-stdlib-interfaces)
  (let ((dir (resolve-stdlib-dir)))
    (let loop ((names default-stdlib-interface-names) (acc '()))
      (if (null? names)
          (reverse acc)
          (let ((path (string-append dir "/" (car names))))
            (if (file-exists? path)
                (loop (cdr names) (cons path acc))
                (loop (cdr names) acc)))))))

(define (split-search-path str)
  (if (or (not str) (string=? str ""))
      '()
      (let ((len (string-length str)))
        (let loop ((i 0) (start 0) (acc '()))
          (cond
            ((= i len)
             (let ((part (substring str start len)))
               (reverse (if (string=? part "") acc (cons part acc)))))
            ((char=? (string-ref str i) #\:)
             (let ((part (substring str start i)))
               (loop (+ i 1) (+ i 1) (if (string=? part "") acc (cons part acc)))))
            (else
             (loop (+ i 1) start acc)))))))

(define (build-search-paths cli-lib-paths)
  (let ((env-paths (split-search-path (get-environment-variable "SCHEME16_LIB_PATH"))))
    (append cli-lib-paths env-paths '("src" "../src" "tests" "../tests" "."))))

(define (form-defines-symbol? form sym)
  (cond
    ((not (pair? form)) #f)
    ((eq? (car form) 'define)
     (let ((target (cadr form)))
       (eq? (if (pair? target) (car target) target) sym)))
    ((eq? (car form) 'begin)
     (let loop ((fs (cdr form)))
       (and (pair? fs)
            (or (form-defines-symbol? (car fs) sym)
                (loop (cdr fs))))))
    (else #f)))

(define (has-scheme-base? split)
  (let ((compiled-bodies (car split))
        (prog-imports (if (and (pair? (cdr split)) (pair? (cddr split))) (caddr split) '()))
        (imported-prefixes (if (and (pair? (cdr split)) (pair? (cddr split)) (pair? (cdddr split))) (cadddr split) '())))
    (or (memq 'lib_scheme_base imported-prefixes)
        (member "lib_scheme_base" imported-prefixes)
        (member '(scheme base) prog-imports)
        (let loop ((fs compiled-bodies))
          (and (pair? fs)
               (or (form-defines-symbol? (car fs) 'lib_scheme_base_flush-output-port)
                   (loop (cdr fs))))))))

(define (drain-temp-declarations! decl-ht)
  (let ((keys (hash-table-keys decl-ht))
        (acc '()))
    (for-each
      (lambda (sym)
        (let ((tags (hash-table-ref/default decl-ht sym '())))
          (for-each
            (lambda (tag)
              (set! acc (cons (list 'declare (list tag sym)) acc)))
            tags)
          (hash-table-delete! decl-ht sym)))
      keys)
    (reverse acc)))

(define (discover-and-expand-library-macros compiled-bodies import-renames raw-body)
  (let* ((ctx (current-compiler-context))
         (saved-macro-env (compiler-context-macro-env ctx))
         (saved-counter (compiler-context-hygiene-counter ctx))
         (saved-hyg-table (compiler-context-hygiene-table ctx))
         (saved-decls (compiler-context-declarations ctx))
         (temp-decls (make-hash-table eq?)))
    (reset-macro-env!)
    (set-compiler-context-declarations! ctx temp-decls)
    (for-each
      (lambda (f)
        (when (and (pair? f) (eq? (car f) 'define-syntax))
          (macro-expand f)))
      compiled-bodies)
    (letrec
      ((expand-top
         (lambda (form)
           (cond
             ((not (pair? form)) (list form))
             ((eq? (car form) 'begin)
              (expand-list (cdr form)))
             ((memq (car form) '(define define-record-type define-c-export define-foreign define-foreign-leaf declare))
              (list form))
             ((eq? (car form) 'define-syntax)
              (macro-expand (rename-expr form import-renames '()))
              (list form))
             ((memq (car form) '(define-kernel-struct define-static-buffer define-static-incbin))
              (let* ((expanded (macro-expand form))
                     (decls (drain-temp-declarations! temp-decls))
                     (forms (expand-top expanded)))
                (append decls forms)))
             ((symbol? (car form))
              (let* ((head (car form))
                     (resolved (let ((p (assq head import-renames))) (if p (cdr p) head)))
                     (cell (and (symbol? resolved) (assq resolved (get-macro-env)))))
                (if (and cell (procedure? (cdr cell)))
                    (let* ((expanded (macro-expand (cons resolved (cdr form))))
                           (decls (drain-temp-declarations! temp-decls))
                           (forms (if (equal? expanded '(void))
                                      '()
                                      (expand-top expanded))))
                      (append decls forms))
                    (list form))))
             (else (list form)))))
       (expand-list
         (lambda (lst)
           (if (null? lst)
               '()
               (append (expand-top (car lst)) (expand-list (cdr lst)))))))
      (let ((result (expand-list raw-body)))
        (set-macro-env! saved-macro-env)
        (set-compiler-context-hygiene-counter! ctx saved-counter)
        (set-compiler-context-hygiene-table! ctx saved-hyg-table)
        (set-compiler-context-declarations! ctx saved-decls)
        result))))

(define repl-defs-box (cons '() '()))

(define (repl-char-whitespace? c)
  (let ((v (char->integer c)))
    (or (= v 32) (= v 9) (= v 10) (= v 13))))

(define (repl-trim-whitespace str)
  (let ((len (string-length str)))
    (let loop-start ((s 0))
      (if (and (< s len) (repl-char-whitespace? (string-ref str s)))
          (loop-start (+ s 1))
          (let loop-end ((e len))
            (if (and (> e s) (repl-char-whitespace? (string-ref str (- e 1))))
                (loop-end (- e 1))
                (substring str s e)))))))

(define (repl-read-all-from-string str)
  (let ((p (make-peekable-port (open-input-string str))))
    (let loop ((acc '()))
      (let ((form (read p)))
        (if (eof-object? form)
            (reverse acc)
            (loop (cons form acc)))))))

(define (repl-extract-define-name form)
  (if (and (pair? form) (eq? (car form) 'define) (pair? (cdr form)))
      (let ((target (cadr form)))
        (cond
          ((symbol? target) target)
          ((and (pair? target) (symbol? (car target))) (car target))
          (else #f)))
      #f))

(define (repl-update-defs! name def-form)
  (let loop ((lst (car repl-defs-box)) (acc '()) (replaced? #f))
    (cond
      ((null? lst)
       (set-car! repl-defs-box
                 (if replaced?
                     (reverse acc)
                     (cons (cons name def-form) (reverse acc)))))
      ((eq? (caar lst) name)
       (loop (cdr lst) (cons (cons name def-form) acc) #t))
      (else
       (loop (cdr lst) (cons (car lst) acc) replaced?)))))

(define (repl-eval-form form)
  (let ((def-name (repl-extract-define-name form)))
    (if def-name
        (begin
          (repl-update-defs! def-name form)
          (jit-eval `(begin ,@(map cdr (reverse (car repl-defs-box))) (void))))
        (if (null? (car repl-defs-box))
            (jit-eval form)
            (jit-eval `(begin ,@(map cdr (reverse (car repl-defs-box))) ,form))))))

(define *freestanding-gc-pending-spec* #f)
(define *freestanding-in-c-runtime-spec* #f)

(define (run-native-repl)
  (display "===============================================\n")
  (display "       Scheme16 Native Self-Hosting REPL      \n")
  (display "===============================================\n")
  (display "Type Scheme expressions and press Enter.\n")
  (display "Type ,q or ,exit to quit.\n\n")
  (flush-output-port (current-output-port))
  (let loop ()
    (display "scheme16> ")
    (flush-output-port (current-output-port))
    (let ((line (repl-read-line)))
      (if (eof-object? line)
          (begin
            (display "\nGoodbye!\n")
            (flush-output-port (current-output-port))
            (void))
          (let ((trimmed (repl-trim-whitespace line)))
            (cond
              ((string=? trimmed "")
               (loop))
              ((or (string=? trimmed ",q") (string=? trimmed ",exit"))
               (display "Goodbye!\n")
               (flush-output-port (current-output-port))
               (void))
              ((or (string=? trimmed ",reset") (string=? trimmed ",clear"))
               (set-car! repl-defs-box '())
               (loop))
              (else
               (let ((forms (repl-read-all-from-string trimmed)))
                 (for-each
                  (lambda (f)
                    (let ((res (repl-eval-form f)))
                      (repl-print-value res)))
                  forms)
                 (loop)))))))))

(define (main args)
  (with-compiler-context
   (make-compiler-context)
   (lambda ()
     (reset-macro-env!)
     (set-invariant-warn-only! #f)
     (letrec ((parse-options (lambda (lst stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter)
                               (cond
                                 ((null? lst)
                                  (let* ((env-getter (get-environment-variable "SCHEME16_FREESTANDING_THREAD_GETTER"))
                                         (effective-getter (or thread-getter
                                                               (and env-getter (not (string=? env-getter "")) env-getter)))
                                         (effective-freestanding? (or freestanding? (and effective-getter #t))))
                                    (values stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? (reverse use-libs) (reverse lib-paths) (reverse files) effective-freestanding? effective-getter)))
                                 ((or (string=? (car lst) "--freestanding") (string=? (car lst) "--kernel"))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t thread-getter))
                                 ((string=? (car lst) "--no-simd")
                                  (set-compiler-context-no-simd?! (current-compiler-context) #t)
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (string=? (car lst) "--feature") (pair? (cdr lst)))
                                  (add-compiler-feature! (cadr lst))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (> (string-length (car lst)) 10)
                                       (string=? (substring (car lst) 0 10) "--feature="))
                                  (add-compiler-feature! (substring (car lst) 10 (string-length (car lst))))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (>= (string-length (car lst)) 15)
                                       (string=? (substring (car lst) 0 15) "--freestanding="))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t (substring (car lst) 15 (string-length (car lst)))))
                                 ((and (>= (string-length (car lst)) 9)
                                       (string=? (substring (car lst) 0 9) "--kernel="))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t (substring (car lst) 9 (string-length (car lst)))))
                                 ((and (>= (string-length (car lst)) 29)
                                       (string=? (substring (car lst) 0 29) "--freestanding-thread-getter="))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t (substring (car lst) 29 (string-length (car lst)))))
                                 ((and (string=? (car lst) "--freestanding-thread-getter") (pair? (cdr lst)))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t (cadr lst)))
                                 ((and (>= (string-length (car lst)) 26)
                                       (string=? (substring (car lst) 0 26) "--freestanding-gc-pending="))
                                  (set! *freestanding-gc-pending-spec* (substring (car lst) 26 (string-length (car lst))))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t thread-getter))
                                 ((and (string=? (car lst) "--freestanding-gc-pending") (pair? (cdr lst)))
                                  (set! *freestanding-gc-pending-spec* (cadr lst))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t thread-getter))
                                 ((and (>= (string-length (car lst)) 28)
                                       (string=? (substring (car lst) 0 28) "--freestanding-in-c-runtime="))
                                  (set! *freestanding-in-c-runtime-spec* (substring (car lst) 28 (string-length (car lst))))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t thread-getter))
                                 ((and (string=? (car lst) "--freestanding-in-c-runtime") (pair? (cdr lst)))
                                  (set! *freestanding-in-c-runtime-spec* (cadr lst))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files #t thread-getter))
                                 ((string=? (car lst) "--stats")
                                  (parse-options (cdr lst) #t dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((string=? (car lst) "--dump-ast")
                                  (parse-options (cdr lst) stats? #t emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((string=? (car lst) "--profile")
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((string=? (car lst) "--warn-invariants")
                                  (set-invariant-warn-only! #t)
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((string=? (car lst) "--jit")
                                  (parse-options (cdr lst) stats? dump-ast? 'jit emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((string=? (car lst) "--repl")
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? #t use-libs lib-paths files freestanding? thread-getter))
                                 ((string=? (car lst) "--use-stdlib")
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out #t repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (or (string=? (car lst) "-L") (string=? (car lst) "--lib-path")) (pair? (cdr lst)))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs (cons (cadr lst) lib-paths) files freestanding? thread-getter))
                                 ((and (> (string-length (car lst)) 2) (string=? (substring (car lst) 0 2) "-L"))
                                  (let* ((raw (substring (car lst) 2 (string-length (car lst))))
                                         (val (if (and (> (string-length raw) 0) (char=? (string-ref raw 0) #\=))
                                                  (substring raw 1 (string-length raw))
                                                  raw)))
                                    (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs (cons val lib-paths) files freestanding? thread-getter)))
                                 ((and (>= (string-length (car lst)) 11) (string=? (substring (car lst) 0 11) "--lib-path="))
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs (cons (substring (car lst) 11 (string-length (car lst))) lib-paths) files freestanding? thread-getter))
                                 ((and (or (string=? (car lst) "--emit-asm") (string=? (car lst) "-S")) (pair? (cdr lst)))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj (cadr lst) compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (or (string=? (car lst) "--emit-obj") (string=? (car lst) "-o")) (pair? (cdr lst)))
                                  (parse-options (cddr lst) stats? dump-ast? (cadr lst) emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (or (string=? (car lst) "--compile-lib") (string=? (car lst) "--compile-library")) (pair? (cdr lst)))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm (cadr lst) interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (or (string=? (car lst) "-i") (string=? (car lst) "--emit-interface")) (pair? (cdr lst)))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm compile-lib (cadr lst) use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter))
                                 ((and (or (string=? (car lst) "--use-lib") (string=? (car lst) "--use-interface")) (pair? (cdr lst)))
                                  (parse-options (cddr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? (cons (cadr lst) use-libs) lib-paths files freestanding? thread-getter))
                                 (else
                                  (parse-options (cdr lst) stats? dump-ast? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths (cons (car lst) files) freestanding? thread-getter))))))
       (call-with-values
         (lambda ()
           (let ((env-dump (get-environment-variable "SCHEME16_DUMP_AST"))
                 (env-stdlib (get-environment-variable "SCHEME16_USE_STDLIB"))
                 (env-gc-pending (get-environment-variable "SCHEME16_FREESTANDING_GC_PENDING"))
                 (env-in-c-rt (get-environment-variable "SCHEME16_FREESTANDING_IN_C_RUNTIME")))
             (when (and env-gc-pending (not (string=? env-gc-pending "")))
               (set! *freestanding-gc-pending-spec* env-gc-pending))
             (when (and env-in-c-rt (not (string=? env-in-c-rt "")))
               (set! *freestanding-in-c-runtime-spec* env-in-c-rt))
             (parse-options (cdr args)
                            #f
                            (and env-dump (not (string=? env-dump "")) (not (string=? env-dump "0")))
                            #f
                            #f
                            #f
                            #f
                            (and env-stdlib (not (string=? env-stdlib "")) (not (string=? env-stdlib "0")))
                            #f
                            '()
                            '()
                            '()
                            #f
                            #f)))
         (lambda (stats? dump-ast-opt? emit-obj emit-asm compile-lib interface-out use-stdlib? repl? use-libs lib-paths files freestanding? thread-getter)
           (set-compiler-context-freestanding?! (current-compiler-context) freestanding?)
           (let* ((dump-ast? (and dump-ast-opt? (not (eq? emit-obj 'jit))))
                  (search-paths (build-search-paths lib-paths))
                  (all-use-libs (if use-stdlib?
                                    (append (collect-existing-stdlib-interfaces) use-libs)
                                    use-libs))
                  (emit-codegen-output
                   (lambda (ast src-name mod-prefix imported-prefixes imported-invariants)
                     (let* ((no-simd? (compiler-context-no-simd? (current-compiler-context)))
                            (imp-raw-fns (let ((e (assq 'raw-fn imported-invariants))) (if e (cdr e) '()))))
                       (if (and emit-asm (not emit-obj))
                           (begin
                             (when (file-exists? emit-asm)
                               (delete-file emit-asm))
                             (let ((mem-port (open-output-string)))
                               (codegen ast mem-port dump-ast? src-name emit-obj mod-prefix imported-prefixes freestanding? thread-getter no-simd? imp-raw-fns *freestanding-gc-pending-spec* *freestanding-in-c-runtime-spec*)
                               (let ((asm-str (get-output-string mem-port))
                                     (out (open-output-file emit-asm)))
                                 (write-string asm-str out)
                                 (close-output-port out))))
                           (codegen ast (current-output-port) dump-ast? src-name emit-obj mod-prefix imported-prefixes freestanding? thread-getter no-simd? imp-raw-fns *freestanding-gc-pending-spec* *freestanding-in-c-runtime-spec*)))))
                  (precompiled-interfaces (map load-interface-file all-use-libs)))
             (when stats?
               (stats-enabled-set! #t)
               (stats-reset!))
             (cond
               (compile-lib
                ;; Separate Library Module Compilation Mode
                (let* ((lib-bundle (stats-time-pass "Pass 1: bundle-library"
                                                    (lambda () (bundle-library-for-separate-compile compile-lib search-paths precompiled-interfaces discover-and-expand-library-macros))))
                       (compiled-bodies (list-ref lib-bundle 0))
                       (renamed-body (list-ref lib-bundle 1))
                       (mod-prefix (list-ref lib-bundle 2))
                       (imported-prefixes (list-ref lib-bundle 3))
                       (interface-sexp (list-ref lib-bundle 4))
                       (imported-inline-defs (list-ref lib-bundle 5))
                       (lib-exports (list-ref lib-bundle 6))
                       (imported-invariants (list-ref lib-bundle 7)))
                  (set-gensym-namespace! mod-prefix)
                  (set-external-inline-env! imported-inline-defs)
                  (set-precompiled-scheme-base! #f)
                  (let* ((expanded-forms (stats-time-pass "Pass 2: macro-expand"
                                                          (lambda () (expand-and-prune-bundled-program (list compiled-bodies renamed-body '()) #t))))
                         (program-expr (bundle-forms->program expanded-forms #f #t))
                         (raw-parsed (stats-time-pass "Pass 3: parse & desugar" (lambda () (desugar-ast (parse program-expr compile-lib)))))
                         (_ (unless (check-preemption-safety! raw-parsed imported-invariants)
                              (when (and emit-asm (file-exists? emit-asm)) (delete-file emit-asm))
                              (when (and emit-obj (string? emit-obj) (file-exists? emit-obj)) (delete-file emit-obj))
                              (exit 1)))
                         (mod-invariants (compute-module-invariants raw-parsed (map cdr lib-exports) imported-invariants))
                         (parsed (strip-invariant-markers raw-parsed))
                         (alphatized (stats-time-pass "Pass 4: alpha-convert" (lambda () (alpha-convert parsed '()))))
                         (optimized (optimize-ast alphatized))
                         (_ (set-external-inline-env! '()))
                         (inline-defs (extract-interface-inline-defs optimized (map cdr lib-exports) mod-prefix imported-prefixes))
                         (full-interface-sexp (append interface-sexp (list (list 'inline-defs inline-defs) (list 'invariants mod-invariants)))))
                    (when interface-out
                      (write-debug-file interface-out full-interface-sexp))
                    (let* ((anf-ast (stats-time-pass "Pass 6: ast->anf" (lambda () (ast->anf optimized))))
                           (analyzed (stats-time-pass "Pass 7: analyze-ast" (lambda () (analyze-ast anf-ast))))
                           (ast (stats-time-pass "Pass 8: closure-convert" (lambda () (closure-convert analyzed)))))
                      (stats-time-pass "Pass 9: codegen"
                                       (lambda () (emit-codegen-output ast compile-lib mod-prefix imported-prefixes imported-invariants)))
                      (set-gensym-namespace! #f)
                      (void)))))
               ((and (null? files) (or repl? (stdin-isatty?)))
                (run-native-repl))
               ((null? files)
                (let* ((stdin-forms (list (read)))
                       (prog-forms (if freestanding? stdin-forms (cons '(import (scheme base)) stdin-forms)))
                       (split (bundle-program-forms-split prog-forms "." search-paths precompiled-interfaces))
                       (imported-prefixes (if (and (pair? (cdr split)) (pair? (cddr split)) (pair? (cdddr split)))
                                              (cadddr split)
                                              '()))
                       (imported-inline-defs (if (and (pair? (cdr split)) (pair? (cddr split)) (pair? (cdddr split)) (pair? (cddddr split)))
                                                 (car (cddddr split))
                                                 '()))
                       (imported-invariants (if (and (pair? (cdr split)) (pair? (cddr split)) (pair? (cdddr split)) (pair? (cddddr split)) (pair? (cdr (cddddr split))))
                                                (cadr (cddddr split))
                                                '()))
                       (no-flush? (or freestanding?
                                      (not (has-scheme-base? split))))
                       (expanded-forms (expand-and-prune-bundled-program split no-flush?))
                       (program-expr (bundle-forms->program expanded-forms #t no-flush?))
                       (raw-parsed (desugar-ast (parse program-expr "<stdin>")))
                       (_ (unless (check-preemption-safety! raw-parsed imported-invariants)
                            (when (and emit-asm (file-exists? emit-asm)) (delete-file emit-asm))
                            (when (and emit-obj (string? emit-obj) (file-exists? emit-obj)) (delete-file emit-obj))
                            (exit 1)))
                       (parsed (strip-invariant-markers raw-parsed))
                       (alphatized (alpha-convert parsed '())))
                  (set-external-inline-env! imported-inline-defs)
                  (set-precompiled-scheme-base! (if (or (memq 'lib_scheme_base imported-prefixes) (member "lib_scheme_base" imported-prefixes)) #t #f))
                  (let* ((optimized (optimize-ast alphatized))
                         (_ (set-external-inline-env! '()))
                         (_ (set-precompiled-scheme-base! #f))
                         (anf-ast (ast->anf optimized))
                         (analyzed (analyze-ast anf-ast))
                         (ast (closure-convert analyzed)))
                    (emit-codegen-output ast "<stdin>" #f imported-prefixes imported-invariants)
                    (void))))
               (else
                ;; Whole-Program or Incremental Link Compilation
                (let ((entry-file (car files)))
                  (let* ((split (stats-time-pass "Pass 1: bundle-program"
                                                 (lambda () (bundle-program-split entry-file search-paths precompiled-interfaces))))
                         (imported-prefixes (if (and (pair? (cdr split)) (pair? (cddr split)) (pair? (cdddr split)))
                                                (cadddr split)
                                                '()))
                         (imported-inline-defs (if (and (pair? (cdr split)) (pair? (cddr split)) (pair? (cdddr split)) (pair? (cddddr split)))
                                                   (car (cddddr split))
                                                   '()))
                         (imported-invariants (if (and (pair? (cdr split)) (pair? (cddr split)) (pair? (cdddr split)) (pair? (cddddr split)) (pair? (cdr (cddddr split))))
                                                  (cadr (cddddr split))
                                                  '()))
                         (no-flush? (or freestanding?
                                        (not (has-scheme-base? split))))
                         (expanded-forms (stats-time-pass "Pass 2: macro-expand" (lambda () (expand-and-prune-bundled-program split no-flush?))))
                         (program-expr (bundle-forms->program expanded-forms #f no-flush?)))
                    (when dump-ast?
                      (write-debug-file "build/expanded.scm" program-expr))
                    (let* ((raw-parsed (stats-time-pass "Pass 3: parse & desugar" (lambda () (desugar-ast (parse program-expr entry-file)))))
                           (_ (unless (check-preemption-safety! raw-parsed imported-invariants)
                                (when (and emit-asm (file-exists? emit-asm)) (delete-file emit-asm))
                                (when (and emit-obj (string? emit-obj) (file-exists? emit-obj)) (delete-file emit-obj))
                                (exit 1)))
                           (parsed (strip-invariant-markers raw-parsed)))
                      (when dump-ast?
                        (write-debug-file "build/parsed-ast.scm" parsed))
                      (let* ((alphatized (stats-time-pass "Pass 4: alpha-convert" (lambda () (alpha-convert parsed '()))))
                             (_ (when dump-ast? (write-debug-file "build/parsed-ast-alphatized.scm" alphatized)))
                             (_ (set-external-inline-env! imported-inline-defs))
                             (_ (set-precompiled-scheme-base! (if (or (memq 'lib_scheme_base imported-prefixes) (member "lib_scheme_base" imported-prefixes)) #t #f)))
                             (optimized (optimize-ast alphatized))
                             (_ (set-external-inline-env! '()))
                             (_ (set-precompiled-scheme-base! #f))
                             (_ (when dump-ast? (write-debug-file "build/ast-optimized.scm" optimized)))
                             (anf-ast (stats-time-pass "Pass 6: ast->anf" (lambda () (ast->anf optimized))))
                             (_ (when dump-ast? (write-debug-file "build/ast-4-anf.scm" anf-ast)))
                             (analyzed (stats-time-pass "Pass 7: analyze-ast" (lambda () (analyze-ast anf-ast))))
                             (_ (when dump-ast? (write-debug-file "build/ast-5-analyzed.scm" analyzed)))
                             (ast (stats-time-pass "Pass 8: closure-convert" (lambda () (closure-convert analyzed)))))
                        (when dump-ast?
                          (write-debug-file "build/ast.scm" ast))
                        (stats-time-pass "Pass 9: codegen"
                                         (lambda () (emit-codegen-output ast entry-file #f imported-prefixes imported-invariants)))
                        (void)))))))
             (when stats?
               (stats-dump)))))))))

(begin
  (collect-garbage)
  (main (command-line)))

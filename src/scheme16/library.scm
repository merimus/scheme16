;;; Scheme16 R7RS Library Definition Parser and Dependency Resolver
(define-library (scheme16 library)
  (export directory-part
          library-name->path
          find-library-file
          parse-library-definition
          inline-includes
          topological-sort
          library-name->prefix
          find-defined-variables
          make-renaming-map
          rename-expr
          rename-expr-list
          bundle-program-forms
          bundle-program-forms-split
          bundle-program
          bundle-program-split)
  (import (scheme base)
          (scheme cxr)
          (scheme file)
          (scheme write)
          (scheme16 compat)
          (scheme16 ast-utils)
          (scheme16 primitives)
          (srfi 1))
  (begin


    ;; Extract directory part from a file path (e.g., "dir/sub/file.scm" -> "dir/sub/")
    (define (directory-part path)
      (let ((len (string-length path)))
        (letrec ((find-slash (lambda (i)
                               (if (< i 0)
                                   -1
                                   (if (= (string-ref-int path i) 47) ; '/'
                                       i
                                       (find-slash (- i 1)))))))
          (let ((slash-idx (find-slash (- len 1))))
            (if (< slash-idx 0)
                ""
                (letrec ((substring (lambda (start end)
                                      (if (< start end)
                                          (string-append (code->string (string-ref-int path start))
                                                         (substring (+ start 1) end))
                                          ""))))
                  (substring 0 (+ slash-idx 1))))))))

    ;; Convert library name (list of symbols/numbers) to file path part (e.g., (foo 64) -> "foo/64")
    (define (library-name->path name)
      (if (null? name)
          ""
          (letrec ((loop (lambda (lst)
                           (if (null? lst)
                               ""
                               (let ((element-str (let ((x (car lst)))
                                                    (if (symbol? x)
                                                        (symbol->string x)
                                                        (if (number? x)
                                                            (number->string x)
                                                            (error 'library-name->path_expects_symbol_or_number x))))))
                                 (if (null? (cdr lst))
                                     element-str
                                     (string-append element-str
                                                    (string-append "/" (loop (cdr lst))))))))))
            (loop name))))

    ;; Locate a library file in load paths, trying both .sld and .scm extensions
    (define (find-library-file name load-paths)
      (let ((rel-path (library-name->path name)))
        (letrec ((try-paths (lambda (paths)
                              (if (null? paths)
                                  #f
                                  (let ((path (car paths)))
                                    (let ((base-path (if (string=? path "") rel-path (string-append path (string-append "/" rel-path)))))
                                      (let ((sld-path (string-append base-path ".sld")))
                                        (if (file-exists? sld-path)
                                            sld-path
                                            (let ((scm-path (string-append base-path ".scm")))
                                              (if (file-exists? scm-path)
                                                  scm-path
                                                  (try-paths (cdr paths))))))))))))
          (try-paths load-paths))))

    ;; Parse a define-library form structure into an association list:
    ;; (name exports imports includes begins)
    (define (parse-library-definition sexp)
      (if (pair? sexp)
          (if (eq? (car sexp) 'define-library)
              (let ((name (cadr sexp))
                    (decls (cddr sexp)))
                (letrec ((parse-decls (lambda (lst exports imports includes begins)
                                        (if (null? lst)
                                            (list name exports imports includes begins)
                                            (let ((decl (car lst)))
                                               (if (eq? (car decl) 'export)
                                                   (parse-decls (cdr lst) (append exports (cdr decl)) imports includes begins)
                                                   (if (eq? (car decl) 'import)
                                                       (parse-decls (cdr lst) exports (append imports (cdr decl)) includes begins)
                                                       (if (eq? (car decl) 'include)
                                                           (parse-decls (cdr lst) exports imports (append includes (cdr decl)) begins)
                                                           (if (eq? (car decl) 'begin)
                                                               (parse-decls (cdr lst) exports imports includes (append begins (cdr decl)))
                                                               (parse-decls (cdr lst) exports imports includes begins))))))))))
                  (parse-decls decls '() '() '() '())))
              #f)
          #f))

    ;; Inline specified includes into a single list of body forms
    (define (inline-includes filenames library-dir)
      (if (null? filenames)
          '()
          (let ((fullpath (string-append library-dir (car filenames))))
            (let ((content (read-file fullpath)))
              (if content
                  (append content (inline-includes (cdr filenames) library-dir))
                  (error 'inline-includes_could_not_read_file fullpath))))))

    ;; Recursively preprocess include forms at the top level of programs
    (define (preprocess-program-includes body parent-dir)
      (if (null? body)
          '()
          (let ((form (car body)))
            (if (and (pair? form) (eq? (car form) 'include) (= (length form) 2) (string? (cadr form)))
                (let ((fullpath (string-append parent-dir (cadr form))))
                  (let ((content (read-file fullpath)))
                    (if content
                        (append (preprocess-program-includes content parent-dir)
                                    (preprocess-program-includes (cdr body) parent-dir))
                        (error 'preprocess-program-includes_could_not_read_file fullpath))))
                (cons form (preprocess-program-includes (cdr body) parent-dir))))))


    ;; Cycle-detecting topological sorter for dependencies
    (define (topological-sort graph)
      (let ((visited-box (cons '() '()))  ; alist box: (node . status) - 1: visiting, 2: visited
            (result-box (cons '() '())))  ; accumulated ordered nodes box
        (letrec ((visit (lambda (node)
                          (let ((status (assoc node (car visited-box))))
                            (if status
                                (if (= (cdr status) 1)
                                    (error 'circular_dependency_detected node)
                                    #t)
                                (begin
                                  (set-car! visited-box (cons (cons node 1) (car visited-box)))
                                  (let ((entry (assoc node graph)))
                                    (if entry
                                        (for-each visit (cdr entry))
                                        #t))
                                  (set-car! visited-box (cons (cons node 2) (remove (lambda (x) (equal? (car x) node)) (car visited-box))))
                                  (set-car! result-box (cons node (car result-box)))))))))
          (for-each visit (map (lambda (x) (car x)) graph))
          (reverse (car result-box)))))

    ;; Convert library name to symbol prefix (e.g., (foo 64) -> lib_foo_64_)
    (define (library-name->prefix name)
      (if (null? name)
          'lib_
          (letrec ((loop (lambda (lst)
                           (if (null? lst)
                               ""
                               (let ((element-str (let ((x (car lst)))
                                                    (if (symbol? x)
                                                        (symbol->string x)
                                                        (if (number? x)
                                                            (number->string x)
                                                            (error 'library-name->prefix_expects_symbol_or_number x))))))
                                 (string-append element-str (string-append "_" (loop (cdr lst)))))))))
            (string->symbol (string-append "lib_" (loop name))))))

    ;; Find all variables defined in a list of expressions
    (define (extract-record-type-defined-names expr)
      (let ((constructor-spec (caddr expr))
            (predicate (cadddr expr))
            (field-specs (cddddr expr)))
        (let ((constructor (car constructor-spec)))
          (cons predicate
                (cons constructor
                      (append-map (lambda (spec)
                                    (let ((accessor (cadr spec))
                                          (mutator (if (= (length spec) 3) (caddr spec) #f)))
                                      (if mutator
                                          (list accessor mutator)
                                          (list accessor))))
                                  field-specs))))))

    (define (find-defined-variables body)
      (if (null? body)
          '()
          (let ((expr (car body)))
            (if (pair? expr)
                (if (eq? (car expr) 'define)
                    (let ((target (cadr expr)))
                      (if (pair? target)
                          (let ((name (car target)))
                            (if (library-primitive? name)
                                (find-defined-variables (cdr body))
                                (cons name (find-defined-variables (cdr body)))))
                          (if (library-primitive? target)
                                (find-defined-variables (cdr body))
                                (cons target (find-defined-variables (cdr body))))))
                    (if (eq? (car expr) 'define-syntax)
                        (let ((target (cadr expr)))
                          (if (library-primitive? target)
                                (find-defined-variables (cdr body))
                                (cons target (find-defined-variables (cdr body)))))
                        (if (eq? (car expr) 'define-record-type)
                            (append (extract-record-type-defined-names expr)
                                    (find-defined-variables (cdr body)))
                            (if (eq? (car expr) 'define-foreign)
                                (let ((target (cadr expr)))
                                  (if (library-primitive? target)
                                      (find-defined-variables (cdr body))
                                      (cons target (find-defined-variables (cdr body)))))
                                (find-defined-variables (cdr body))))))
                (find-defined-variables (cdr body))))))

    ;; Make a renaming map: alist of (var . lib_prefix_var)
    (define (make-renaming-map defined-vars prefix)
      (map (lambda (v)
             (cons v (string->symbol (string-append (symbol->string prefix) (symbol->string v)))))
           defined-vars))

    ;; Extract parameters as a flat list of symbols from parameter specs
    (define (extract-params params)
      (if (null? params)
          '()
          (if (symbol? params)
              (list params)
              (cons (car params) (extract-params (cdr params))))))

    ;; Rename a quasiquoted expression recursively based on renaming-map and environment.
    ;; Only expressions inside unquote or unquote-splicing at depth 0 are renamed.
    (define (rename-quasiquote datum renaming-map env depth)
      (cond
        ((pair? datum)
         (cond
           ((eq? (car datum) 'quasiquote)
            (cons 'quasiquote (rename-quasiquote (cdr datum) renaming-map env (+ depth 1))))
           ((eq? (car datum) 'unquote)
            (if (= depth 0)
                (cons 'unquote (rename-expr-list (cdr datum) renaming-map env))
                (cons 'unquote (rename-quasiquote (cdr datum) renaming-map env (- depth 1)))))
           ((and (pair? (car datum)) (eq? (caar datum) 'unquote-splicing))
            (if (= depth 0)
                (cons (cons 'unquote-splicing (rename-expr-list (cdar datum) renaming-map env))
                      (rename-quasiquote (cdr datum) renaming-map env depth))
                (cons (rename-quasiquote (car datum) renaming-map env depth)
                      (rename-quasiquote (cdr datum) renaming-map env depth))))
           (else
            (cons (rename-quasiquote (car datum) renaming-map env depth)
                  (rename-quasiquote (cdr datum) renaming-map env depth)))))
        ((vector? datum)
         (list->vector (rename-quasiquote (vector->list datum) renaming-map env depth)))
        (else datum)))

    ;; Rename S-expressions inside macro templates/transformers (no lexical binding tracking)
    (define (rename-template-expr expr renaming-map env)
      (if (symbol? expr)
          (if (memq expr env)
              expr
              (let ((entry (assoc expr renaming-map)))
                (if entry
                    (cdr entry)
                    expr)))
          (if (pair? expr)
              (let ((head (car expr)))
                (if (eq? head 'quote)
                    expr
                    (cons (rename-template-expr (car expr) renaming-map env)
                          (rename-template-expr-list (cdr expr) renaming-map env))))
              (if (vector? expr)
                  (list->vector (rename-template-expr-list (vector->list expr) renaming-map env))
                  expr))))

    (define (rename-template-expr-list lst renaming-map env)
      (if (null? lst)
          '()
          (if (pair? lst)
              (cons (rename-template-expr (car lst) renaming-map env)
                    (rename-template-expr-list (cdr lst) renaming-map env))
              (rename-template-expr lst renaming-map env))))

    ;; Rename an expression recursively based on renaming-map and local environment
    (define (rename-expr expr renaming-map env)
      (if (symbol? expr)
          (if (memq expr env)
              expr
              (let ((entry (assoc expr renaming-map)))
                (if entry
                    (cdr entry)
                    expr)))
          (if (pair? expr)
              (let* ((loc (lookup-source-loc expr))
                     (res
                      (let ((head (car expr)))
                        (if (eq? head 'quote)
                            expr
                            (if (eq? head 'quasiquote)
                                (cons 'quasiquote (rename-quasiquote (cdr expr) renaming-map env 0))
                                (if (eq? head 'case)
                                    (let ((key-expr (cadr expr))
                                          (clauses (cddr expr)))
                                      (cons 'case
                                            (cons (rename-expr key-expr renaming-map env)
                                                  (map (lambda (clause)
                                                         (if (eq? (car clause) 'else)
                                                             (cons 'else (rename-expr-list (cdr clause) renaming-map env))
                                                             (cons (car clause)
                                                                   (rename-expr-list (cdr clause) renaming-map env))))
                                                       clauses))))
                                (if (eq? head 'define-foreign)
                                    (let ((target (cadr expr))
                                          (rest (cddr expr)))
                                      (cons 'define-foreign
                                            (cons (rename-expr target renaming-map env) rest)))
                                    (if (eq? head 'define-syntax)
                                    (let ((target (cadr expr))
                                          (val (caddr expr)))
                                      (cons 'define-syntax
                                            (cons (rename-expr target renaming-map env)
                                                  (cons (rename-template-expr val renaming-map env) '()))))
                                    (if (eq? head 'define)
                                        (let ((target (cadr expr)))
                                          (if (pair? target)
                                              (let ((f (car target))
                                                    (args (cdr target))
                                                    (body (cddr expr)))
                                                (let ((new-f (rename-expr f renaming-map env))
                                                      (new-env (append (extract-params args) env)))
                                                  (cons 'define (cons (cons new-f args) (rename-expr-list body renaming-map new-env)))))
                                              (let ((val (caddr expr)))
                                                (cons 'define (cons (rename-expr target renaming-map env) (cons (rename-expr val renaming-map env) '()))))))
                                        (if (eq? head 'lambda)
                                            (let ((params (cadr expr))
                                                  (body (cddr expr)))
                                              (let ((new-env (append (extract-params params) env)))
                                                (cons 'lambda (cons params (rename-expr-list body renaming-map new-env)))))
                                            (if (and (eq? head 'let)
                                                     (pair? (cdr expr))
                                                     (if (symbol? (cadr expr))
                                                         (and (pair? (cddr expr))
                                                              (let ((bindings (caddr expr)))
                                                                (or (null? bindings)
                                                                    (and (pair? bindings) (pair? (car bindings))))))
                                                         (let ((bindings (cadr expr)))
                                                           (or (null? bindings)
                                                               (and (pair? bindings) (pair? (car bindings)))))))
                                                (if (symbol? (cadr expr))
                                                    ;; Named let! (let name ((var val) ...) body ...)
                                                    (let ((name (cadr expr))
                                                          (bindings (caddr expr))
                                                          (body (cdddr expr)))
                                                      (let ((new-bindings (map (lambda (b) (list (car b) (rename-expr (cadr b) renaming-map env))) bindings))
                                                            (new-env (cons name (append (map (lambda (x) (car x)) bindings) env))))
                                                        (cons 'let (cons name (cons new-bindings (rename-expr-list body renaming-map new-env))))))
                                                    ;; Standard let
                                                    (let ((bindings (cadr expr))
                                                          (body (cddr expr)))
                                                      (let ((new-bindings (map (lambda (b) (list (car b) (rename-expr (cadr b) renaming-map env))) bindings))
                                                            (new-env (append (map (lambda (x) (car x)) bindings) env)))
                                                        (cons 'let (cons new-bindings (rename-expr-list body renaming-map new-env))))))
                                                (if (and (eq? head 'letrec)
                                                         (pair? (cdr expr))
                                                         (let ((bindings (cadr expr)))
                                                           (or (null? bindings)
                                                               (and (pair? bindings) (pair? (car bindings))))))
                                                    (let ((bindings (cadr expr))
                                                          (body (cddr expr)))
                                                      (let ((new-env (append (map (lambda (x) (car x)) bindings) env)))
                                                        (let ((new-bindings (map (lambda (b) (list (car b) (rename-expr (cadr b) renaming-map new-env))) bindings)))
                                                          (cons 'letrec (cons new-bindings (rename-expr-list body renaming-map new-env))))))
                                                    (cons (rename-expr (car expr) renaming-map env)
                                                          (rename-expr-list (cdr expr) renaming-map env))))))))))))))
                (if (and loc (pair? res))
                    (record-source-loc! res loc))
                res)
              (if (vector? expr)
                  (list->vector (rename-expr-list (vector->list expr) renaming-map env))
                  expr))))

    ;; Rename a list of expressions
    (define (rename-expr-list lst renaming-map env)
      (if (null? lst)
          '()
          (if (pair? lst)
              (let* ((loc (lookup-source-loc lst))
                     (res (cons (rename-expr (car lst) renaming-map env)
                                (rename-expr-list (cdr lst) renaming-map env))))
                (if loc (record-source-loc! res loc))
                res)
              (rename-expr lst renaming-map env))))

    ;; Extract import specs from main program expressions
    (define (extract-program-imports exprs)
      (if (null? exprs)
          '()
          (let ((expr (car exprs)))
            (if (pair? expr)
                (if (eq? (car expr) 'import)
                    (append (cdr expr) (extract-program-imports (cdr exprs)))
                    (extract-program-imports (cdr exprs)))
                (extract-program-imports (cdr exprs))))))

    ;; Extract non-import body expressions from main program
    (define (extract-program-body exprs)
      (if (null? exprs)
          '()
          (let ((expr (car exprs)))
            (if (pair? expr)
                (if (eq? (car expr) 'import)
                    (extract-program-body (cdr exprs))
                    (cons expr (extract-program-body (cdr exprs))))
                (cons expr (extract-program-body (cdr exprs)))))))



    ;; Check if library is a standard system library
    (define (system-library? name)
      (if (null? name)
          #f
          (if (equal? name '(scheme16 compat))
              #f
              (let ((head (car name)))
                (if (eq? head 'scheme)
                      (if (or (equal? name '(scheme base))
                              (equal? name '(scheme cxr))
                              (equal? name '(scheme file))
                              (equal? name '(scheme char))
                              (equal? name '(scheme lazy))
                              (equal? name '(scheme process-context))
                              (equal? name '(scheme read))
                              (equal? name '(scheme write))
                              (equal? name '(scheme case-lambda))
                              (equal? name '(scheme inexact))
                              (equal? name '(scheme complex))
                              (equal? name '(scheme time))
                              (equal? name '(scheme thread))
                              (equal? name '(scheme match)))
                          #f
                          #t)
                    #f)))))

    ;; Recursively load dependencies and build the parsed library graph
    (define (load-library-dependency-graph pending-libs load-paths loaded-graph)
      (if (null? pending-libs)
          loaded-graph
          (let ((lib-name (car pending-libs)))
            (if (assoc lib-name loaded-graph)
                (load-library-dependency-graph (cdr pending-libs) load-paths loaded-graph)
                (if (system-library? lib-name)
                    ;; System libraries are mapped to empty bodies
                    (let ((empty-parsed '(() () () () "")))
                      (load-library-dependency-graph (cdr pending-libs)
                                                     load-paths
                                                     (cons (cons lib-name empty-parsed) loaded-graph)))
                    (let ((file (find-library-file lib-name load-paths)))
                      (if file
                          (let ((content (read-file file)))
                            (if content
                                (let ((parsed (parse-library-definition (car content))))
                                  (if parsed
                                      (let ((exports (cadr parsed))
                                            (imports (caddr parsed))
                                            (includes (cadddr parsed))
                                            (begins (car (cddddr parsed)))
                                            (parent-dir (directory-part file)))
                                        (let ((lib-entry (list exports imports includes begins parent-dir)))
                                          (load-library-dependency-graph (append imports (cdr pending-libs))
                                                                         load-paths
                                                                         (cons (cons lib-name lib-entry) loaded-graph))))
                                      (error 'parse-library-definition_failed file)))
                                (error 'read-file_failed file)))
                          (error 'library_not_found lib-name))))))))

    ;; Helper to collect renames from imported library exports
    (define (gather-import-renames imports global-export-maps)
      (if (null? imports)
          '()
          (let ((lib (car imports)))
            (let ((entry (assoc lib global-export-maps)))
              (if entry
                  (append (cdr entry) (gather-import-renames (cdr imports) global-export-maps))
                  (gather-import-renames (cdr imports) global-export-maps))))))

    (define library-bundle-cache-box (cons '() '()))

    ;; Bundle a list of top-level program forms with their imported libraries, returning (list compiled-bodies renamed-prog prog-imports)
    (define (bundle-program-forms-split prog-content parent-dir load-paths)
      (let* ((prog-imports (extract-program-imports prog-content))
             (prog-body (extract-program-body prog-content))
             (cache-key (list prog-imports load-paths))
             (cached (assoc cache-key (car library-bundle-cache-box)))
             (lib-pair
              (if cached
                  (cdr cached)
                  (let ((loaded-graph (load-library-dependency-graph prog-imports load-paths '())))
                    (letrec ((build-dep-list (lambda (graph)
                                               (if (null? graph)
                                                   '()
                                                   (let ((entry (car graph)))
                                                     (cons (cons (car entry) (cadr (cdr entry)))
                                                           (build-dep-list (cdr graph))))))))
                      (let ((dep-graph (build-dep-list loaded-graph)))
                        (let ((sorted-libs (topological-sort dep-graph)))
                          (letrec ((process-libs (lambda (libs global-export-maps compiled-bodies)
                                                   (if (null? libs)
                                                       (cons global-export-maps compiled-bodies)
                                                       (let ((lib (car libs)))
                                                         (if (system-library? lib)
                                                             (process-libs (cdr libs) global-export-maps compiled-bodies)
                                                             (let ((entry (assoc lib loaded-graph)))
                                                               (let ((exports (car (cdr entry)))
                                                                     (imports (cadr (cdr entry)))
                                                                     (includes (caddr (cdr entry)))
                                                                     (begins (cadddr (cdr entry)))
                                                                     (lib-parent-dir (car (cddddr (cdr entry)))))
                                                                 (let ((body (append begins (inline-includes includes lib-parent-dir)))
                                                                       (prefix (library-name->prefix lib)))
                                                                   (let ((defined-vars (find-defined-variables body)))
                                                                     (let ((local-rmap (make-renaming-map defined-vars prefix)))
                                                                       (letrec ((build-exports (lambda (exps)
                                                                                                 (if (null? exps)
                                                                                                     '()
                                                                                                     (let ((e (car exps)))
                                                                                                       (let ((match (assoc e local-rmap)))
                                                                                                         (if match
                                                                                                             (cons (cons e (cdr match)) (build-exports (cdr exps)))
                                                                                                             (if (library-primitive? e)
                                                                                                                 (cons (cons e e) (build-exports (cdr exps)))
                                                                                                                 (let ((imported-renames (gather-import-renames imports global-export-maps)))
                                                                                                                   (let ((imatch (assoc e imported-renames)))
                                                                                                                     (if imatch
                                                                                                                         (cons (cons e (cdr imatch)) (build-exports (cdr exps)))
                                                                                                                         (error 'export_not_defined_or_imported e))))))))))))
                                                                         (let ((lib-exports (build-exports exports)))
                                                                           (let ((import-renames (gather-import-renames imports global-export-maps)))
                                                                             (let ((combined-rmap (append local-rmap import-renames)))
                                                                               (let ((renamed-body (rename-expr-list body combined-rmap '())))
                                                                                 (process-libs (cdr libs)
                                                                                               (cons (cons lib lib-exports) global-export-maps)
                                                                                               (append compiled-bodies renamed-body))))))))))))))))))
                            (let* ((res (process-libs sorted-libs '() '()))
                                   (global-export-maps (car res))
                                   (compiled-bodies (cdr res))
                                   (prog-renames (gather-import-renames prog-imports global-export-maps))
                                   (new-pair (cons compiled-bodies prog-renames)))
                              (set-car! library-bundle-cache-box (cons (cons cache-key new-pair) (car library-bundle-cache-box)))
                              new-pair)))))))))
        (let* ((compiled-bodies (car lib-pair))
               (prog-renames (cdr lib-pair))
               (preprocessed-prog (preprocess-program-includes prog-body parent-dir))
               (renamed-prog (rename-expr-list preprocessed-prog prog-renames '())))
          (list compiled-bodies renamed-prog prog-imports))))

    (define (bundle-program-forms prog-content parent-dir load-paths)
      (let ((split (bundle-program-forms-split prog-content parent-dir load-paths)))
        (append (car split) (cadr split))))

    ;; Main Whole-Program S-expression Library Bundler/Linker
    (define (bundle-program-split entry-file load-paths)
      (let ((prog-content (read-file entry-file)))
        (if prog-content
            (bundle-program-forms-split prog-content (directory-part entry-file) load-paths)
            (error 'bundle-program_could_not_read_entry entry-file))))

    (define (bundle-program entry-file load-paths)
      (let ((split (bundle-program-split entry-file load-paths)))
        (append (car split) (cadr split))))
  ))

;;; Scheme16 R7RS Library Definition Parser and Dependency Resolver
(define-library (scheme16 library)
  (export directory-part
          library-name->path
          find-library-file
          parse-library-definition
          inline-includes
          string=?
          append
          topological-sort
          library-name->prefix
          find-defined-variables
          make-renaming-map
          rename-expr
          rename-expr-list)
  (import (scheme base)
          (scheme cxr)
          (scheme16 compat))
  (begin
    ;; Helper: string equality
    (define (string=? s1 s2)
      (let ((len1 (string-length s1))
            (len2 (string-length s2)))
        (if (= len1 len2)
            (letrec ((loop (lambda (i)
                             (if (= i len1)
                                 #t
                                 (if (= (string-ref-int s1 i) (string-ref-int s2 i))
                                     (loop (+ i 1))
                                     #f)))))
              (loop 0))
            #f)))

    ;; Helper: list append
    (define (append l1 l2)
      (if (null? l1)
          l2
          (cons (car l1) (append (cdr l1) l2))))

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
                                      (if (>= start end)
                                          ""
                                          (string-append (code->string (string-ref-int path start))
                                                         (substring (+ start 1) end))))))
                  (substring 0 (+ slash-idx 1))))))))

    ;; Convert library name (list of symbols) to file path part (e.g., (foo bar) -> "foo/bar")
    (define (library-name->path name)
      (if (null? name)
          ""
          (letrec ((loop (lambda (lst)
                           (if (null? lst)
                               ""
                               (if (null? (cdr lst))
                                   (symbol->string (car lst))
                                   (string-append (symbol->string (car lst))
                                                  (string-append "/" (loop (cdr lst)))))))))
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
                                        (if (read-file sld-path)
                                            sld-path
                                            (let ((scm-path (string-append base-path ".scm")))
                                              (if (read-file scm-path)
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

    ;; Helper: remove key from association list
    (define (remove-from-alist key alist)
      (if (null? alist)
          '()
          (if (equal? key (caar alist))
              (cdr alist)
              (cons (car alist) (remove-from-alist key (cdr alist))))))

    ;; Cycle-detecting topological sorter for dependencies
    (define (topological-sort graph)
      (let ((visited '())  ; alist: (node . status) - 1: visiting, 2: visited
            (result '()))  ; accumulated ordered nodes
        (letrec ((visit (lambda (node)
                          (let ((status (assoc node visited)))
                            (if status
                                (if (= (cdr status) 1)
                                    (error 'circular_dependency_detected node)
                                    #t)
                                (begin
                                  (set! visited (cons (cons node 1) visited))
                                  (let ((entry (assoc node graph)))
                                    (if entry
                                        (letrec ((visit-list (lambda (lst)
                                                               (if (null? lst)
                                                                   #t
                                                                   (begin
                                                                     (visit (car lst))
                                                                     (visit-list (cdr lst)))))))
                                          (visit-list (cdr entry)))
                                        #t))
                                  (set! visited (cons (cons node 2) (remove-from-alist node visited)))
                                  (set! result (cons node result))))))))
          (letrec ((visit-all (lambda (lst)
                                (if (null? lst)
                                    #t
                                    (begin
                                      (visit (car lst))
                                      (visit-all (cdr lst)))))))
            (visit-all (map car graph))
            (reverse result)))))

    ;; Convert library name to symbol prefix (e.g., (foo bar) -> lib_foo_bar_)
    (define (library-name->prefix name)
      (if (null? name)
          'lib_
          (letrec ((loop (lambda (lst)
                           (if (null? lst)
                               ""
                               (string-append (symbol->string (car lst)) (string-append "_" (loop (cdr lst))))))))
            (string->symbol (string-append "lib_" (loop name))))))

    ;; Find all variables defined in a list of expressions
    (define (find-defined-variables body)
      (if (null? body)
          '()
          (let ((expr (car body)))
            (if (pair? expr)
                (if (eq? (car expr) 'define)
                    (let ((target (cadr expr)))
                      (if (pair? target)
                          (cons (car target) (find-defined-variables (cdr body)))
                          (cons target (find-defined-variables (cdr body)))))
                    (find-defined-variables (cdr body)))
                (find-defined-variables (cdr body))))))

    ;; Make a renaming map: alist of (var . lib_prefix_var)
    (define (make-renaming-map defined-vars prefix)
      (if (null? defined-vars)
          '()
          (let ((v (car defined-vars)))
            (let ((new-symbol (string->symbol (string-append (symbol->string prefix) (symbol->string v)))))
              (cons (cons v new-symbol) (make-renaming-map (cdr defined-vars) prefix))))))

    ;; Extract parameters as a flat list of symbols from parameter specs
    (define (extract-params params)
      (if (null? params)
          '()
          (if (symbol? params)
              (list params)
              (cons (car params) (extract-params (cdr params))))))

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
              (let ((head (car expr)))
                (if (eq? head 'quote)
                    expr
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
                            (if (eq? head 'let)
                                (let ((bindings (cadr expr))
                                      (body (cddr expr)))
                                  (letrec ((rename-bindings (lambda (b-list)
                                                              (if (null? b-list)
                                                                  '()
                                                                  (let ((b (car b-list)))
                                                                    (cons (list (car b) (rename-expr (cadr b) renaming-map env))
                                                                          (rename-bindings (cdr b-list))))))))
                                    (let ((new-bindings (rename-bindings bindings))
                                          (new-env (append (map car bindings) env)))
                                      (cons 'let (cons new-bindings (rename-expr-list body renaming-map new-env))))))
                                (if (eq? head 'letrec)
                                    (let ((bindings (cadr expr))
                                          (body (cddr expr)))
                                      (let ((new-env (append (map car bindings) env)))
                                        (letrec ((rename-rec-bindings (lambda (b-list)
                                                                        (if (null? b-list)
                                                                            '()
                                                                            (let ((b (car b-list)))
                                                                              (cons (list (car b) (rename-expr (cadr b) renaming-map new-env))
                                                                                    (rename-rec-bindings (cdr b-list))))))))
                                          (let ((new-bindings (rename-rec-bindings bindings)))
                                            (cons 'letrec (cons new-bindings (rename-expr-list body renaming-map new-env)))))))
                                    (cons (rename-expr (car expr) renaming-map env)
                                          (rename-expr-list (cdr expr) renaming-map env))))))))
              expr)))

    ;; Rename a list of expressions
    (define (rename-expr-list lst renaming-map env)
      (if (null? lst)
          '()
          (if (pair? lst)
              (cons (rename-expr (car lst) renaming-map env)
                    (rename-expr-list (cdr lst) renaming-map env))
              (rename-expr lst renaming-map env))))
))

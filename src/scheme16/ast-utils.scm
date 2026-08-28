(define-library (scheme16 ast-utils)
  (export ast-atom?
          ast-leaf-tag?
          remove-duplicates
          lambda-free-vars

          ;; Lambda
          make-ast-lambda
          ast-lambda?
          ast-lambda-args
          ast-lambda-body
          ast-lambda-fvs
          ast-lambda-word-count
          ast-lambda-escaping?
          ast-lambda-debug-name
          ast-lambda-with-body
          ast-lambda-with-word-count

          ;; LambdaRest
          make-ast-lambda-rest
          ast-lambda-rest?
          ast-lambda-rest-fixed-args
          ast-lambda-rest-rest-arg
          ast-lambda-rest-body
          ast-lambda-rest-fvs
          ast-lambda-rest-word-count
          ast-lambda-rest-escaping?
          ast-lambda-rest-debug-name
          ast-lambda-rest-with-body

          ;; LambdaLabel
          make-ast-lambda-label
          ast-lambda-label?
          ast-lambda-label-name
          ast-lambda-label-env-var
          ast-lambda-label-args
          ast-lambda-label-body
          ast-lambda-label-word-count
          ast-lambda-label-debug-name
          ast-lambda-label-with-body-and-word-count

          ;; LambdaRestLabel
          make-ast-lambda-rest-label
          ast-lambda-rest-label?
          ast-lambda-rest-label-name
          ast-lambda-rest-label-env-var
          ast-lambda-rest-label-fixed-args
          ast-lambda-rest-label-rest-arg
          ast-lambda-rest-label-body
          ast-lambda-rest-label-word-count
          ast-lambda-rest-label-debug-name
          ast-lambda-rest-label-with-body-and-word-count

          ;; Core Nodes
          make-ast-program ast-program? ast-program-bindings ast-program-body ast-program-lifted
          make-ast-let ast-let? ast-let-bindings ast-let-body
          make-ast-letrec ast-letrec? ast-letrec-bindings ast-letrec-body ast-letrec-fvs
          make-ast-if ast-if? ast-if-test ast-if-consequent ast-if-alternate
          make-ast-setvar ast-setvar? ast-setvar-var ast-setvar-val
          make-ast-app ast-app? ast-app-proc ast-app-args
          make-ast-make-closure ast-make-closure? ast-make-closure-label ast-make-closure-env-args
          make-ast-closure-call ast-closure-call? ast-closure-call-proc ast-closure-call-args
          make-ast-var ast-var? ast-var-name
          parse-location-string
          count-setvars
          collect-mutated-vars
          collect-captured-vars)
  (import (scheme base)
          (scheme list)
          (scheme cxr)
          (srfi 1)
          (srfi 69))
  (begin
    (define (parse-location-string loc-str)
      (if (or (not (string? loc-str)) (string=? loc-str ""))
          (list "unknown" 0 0)
          (let loop ((chars (string->list loc-str)) (parts '()) (curr '()))
            (cond
              ((null? chars)
               (let ((all-parts (reverse (cons (list->string (reverse curr)) parts))))
                 (cond
                   ((>= (length all-parts) 3)
                    (list (car all-parts)
                          (or (string->number (cadr all-parts)) 0)
                          (or (string->number (caddr all-parts)) 0)))
                   ((= (length all-parts) 2)
                    (list (car all-parts)
                          (or (string->number (cadr all-parts)) 0)
                          0))
                   (else
                    (list (car all-parts) 0 0)))))
              ((eq? (car chars) #\:)
               (loop (cdr chars) (cons (list->string (reverse curr)) parts) '()))
              (else
               (loop (cdr chars) parts (cons (car chars) curr)))))))

    (define ast-leaf-tags '(Int Flonum Char Bool LitStr LitSym Var Null Void))

    (define (ast-leaf-tag? tag)
      (if (memq tag ast-leaf-tags) #t #f))

    (define (ast-atom? expr)
      (and (pair? expr)
           (ast-leaf-tag? (car expr))))

    (define (remove-duplicates lst)
      (if (or (null? lst) (null? (cdr lst)))
          lst
          (let ((ht (make-hash-table eq?)))
            (let loop ((l lst) (acc '()))
              (if (null? l)
                  (reverse acc)
                  (let ((item (car l)))
                    (if (hash-table-ref/default ht item #f)
                        (loop (cdr l) acc)
                        (begin
                          (hash-table-set! ht item #t)
                          (loop (cdr l) (cons item acc))))))))))

    ;; --- Lambda Accessors & Constructors ---
    (define (make-ast-lambda args body . opts)
      (cond
        ((null? opts) (list 'Lambda args body))
        ((= (length opts) 1) (list 'Lambda args body (car opts)))
        ((= (length opts) 2) (list 'Lambda args body (car opts) (cadr opts)))
        ((= (length opts) 3) (list 'Lambda args body (car opts) (cadr opts) (caddr opts)))
        (else (list 'Lambda args body (car opts) (cadr opts) (caddr opts) (cadddr opts)))))

    (define (ast-lambda? node)
      (and (pair? node) (eq? (car node) 'Lambda)))

    (define (ast-lambda-args node) (cadr node))
    (define (ast-lambda-body node) (caddr node))
    (define (ast-lambda-fvs node) (if (> (length node) 3) (list-ref node 3) '()))
    (define (ast-lambda-word-count node) (if (> (length node) 4) (list-ref node 4) 0))
    (define (ast-lambda-escaping? node) (if (> (length node) 5) (list-ref node 5) #t))
    (define (ast-lambda-debug-name node) (if (> (length node) 6) (list-ref node 6) #f))

    (define (ast-lambda-with-body node new-body)
      (let ((len (length node)))
        (cond
          ((<= len 3) (make-ast-lambda (ast-lambda-args node) new-body))
          ((= len 4) (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node)))
          ((= len 5) (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node) (ast-lambda-word-count node)))
          ((= len 6) (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node) (ast-lambda-word-count node) (ast-lambda-escaping? node)))
          (else (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node) (ast-lambda-word-count node) (ast-lambda-escaping? node) (ast-lambda-debug-name node))))))

    (define (ast-lambda-with-word-count node new-word-count)
      (make-ast-lambda (ast-lambda-args node)
                        (ast-lambda-body node)
                        (ast-lambda-fvs node)
                        new-word-count
                        (ast-lambda-escaping? node)
                        (ast-lambda-debug-name node)))

    (define (lambda-free-vars expr)
      (if (ast-lambda? expr)
          (ast-lambda-fvs expr)
          (ast-lambda-rest-fvs expr)))

    ;; --- LambdaRest Accessors & Constructors ---
    (define (make-ast-lambda-rest fixed-args rest-arg body . opts)
      (cond
        ((null? opts) (list 'LambdaRest fixed-args rest-arg body))
        ((= (length opts) 1) (list 'LambdaRest fixed-args rest-arg body (car opts)))
        ((= (length opts) 2) (list 'LambdaRest fixed-args rest-arg body (car opts) (cadr opts)))
        ((= (length opts) 3) (list 'LambdaRest fixed-args rest-arg body (car opts) (cadr opts) (caddr opts)))
        (else (list 'LambdaRest fixed-args rest-arg body (car opts) (cadr opts) (caddr opts) (cadddr opts)))))

    (define (ast-lambda-rest? node)
      (and (pair? node) (eq? (car node) 'LambdaRest)))

    (define (ast-lambda-rest-fixed-args node) (cadr node))
    (define (ast-lambda-rest-rest-arg node) (caddr node))
    (define (ast-lambda-rest-body node) (cadddr node))
    (define (ast-lambda-rest-fvs node) (if (> (length node) 4) (list-ref node 4) '()))
    (define (ast-lambda-rest-word-count node) (if (> (length node) 5) (list-ref node 5) 0))
    (define (ast-lambda-rest-escaping? node) (if (> (length node) 6) (list-ref node 6) #t))
    (define (ast-lambda-rest-debug-name node) (if (> (length node) 7) (list-ref node 7) #f))

    (define (ast-lambda-rest-with-body node new-body)
      (let ((len (length node)))
        (cond
          ((<= len 4) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body))
          ((= len 5) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node)))
          ((= len 6) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node) (ast-lambda-rest-word-count node)))
          ((= len 7) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node) (ast-lambda-rest-word-count node) (ast-lambda-rest-escaping? node)))
          (else (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node) (ast-lambda-rest-word-count node) (ast-lambda-rest-escaping? node) (ast-lambda-rest-debug-name node))))))

    ;; --- LambdaLabel Accessors & Constructors ---
    (define (make-ast-lambda-label label env-var args body word-count . opts)
      (if (null? opts)
          (list 'LambdaLabel label env-var args body word-count)
          (list 'LambdaLabel label env-var args body word-count (car opts))))

    (define (ast-lambda-label? node)
      (and (pair? node) (eq? (car node) 'LambdaLabel)))

    (define (ast-lambda-label-name node) (cadr node))
    (define (ast-lambda-label-env-var node) (caddr node))
    (define (ast-lambda-label-args node) (cadddr node))
    (define (ast-lambda-label-body node) (list-ref node 4))
    (define (ast-lambda-label-word-count node) (list-ref node 5))
    (define (ast-lambda-label-debug-name node) (if (> (length node) 6) (list-ref node 6) #f))

    (define (ast-lambda-label-with-body-and-word-count node new-body new-word-count)
      (let ((dbg (ast-lambda-label-debug-name node)))
        (if dbg
            (make-ast-lambda-label (ast-lambda-label-name node)
                                  (ast-lambda-label-env-var node)
                                  (ast-lambda-label-args node)
                                  new-body
                                  new-word-count
                                  dbg)
            (make-ast-lambda-label (ast-lambda-label-name node)
                                  (ast-lambda-label-env-var node)
                                  (ast-lambda-label-args node)
                                  new-body
                                  new-word-count))))

    ;; --- LambdaRestLabel Accessors & Constructors ---
    (define (make-ast-lambda-rest-label label env-var fixed-args rest-arg body word-count . opts)
      (if (null? opts)
          (list 'LambdaRestLabel label env-var fixed-args rest-arg body word-count)
          (list 'LambdaRestLabel label env-var fixed-args rest-arg body word-count (car opts))))

    (define (ast-lambda-rest-label? node)
      (and (pair? node) (eq? (car node) 'LambdaRestLabel)))

    (define (ast-lambda-rest-label-name node) (cadr node))
    (define (ast-lambda-rest-label-env-var node) (caddr node))
    (define (ast-lambda-rest-label-fixed-args node) (cadddr node))
    (define (ast-lambda-rest-label-rest-arg node) (list-ref node 4))
    (define (ast-lambda-rest-label-body node) (list-ref node 5))
    (define (ast-lambda-rest-label-word-count node) (list-ref node 6))
    (define (ast-lambda-rest-label-debug-name node) (if (> (length node) 7) (list-ref node 7) #f))

    (define (ast-lambda-rest-label-with-body-and-word-count node new-body new-word-count)
      (let ((dbg (ast-lambda-rest-label-debug-name node)))
        (if dbg
            (make-ast-lambda-rest-label (ast-lambda-rest-label-name node)
                                       (ast-lambda-rest-label-env-var node)
                                       (ast-lambda-rest-label-fixed-args node)
                                       (ast-lambda-rest-label-rest-arg node)
                                       new-body
                                       new-word-count
                                       dbg)
            (make-ast-lambda-rest-label (ast-lambda-rest-label-name node)
                                       (ast-lambda-rest-label-env-var node)
                                       (ast-lambda-rest-label-fixed-args node)
                                       (ast-lambda-rest-label-rest-arg node)
                                       new-body
                                       new-word-count))))

    ;; --- Common Core Node Accessors ---
    (define (make-ast-program bindings body lifted) (list 'Program bindings body lifted))
    (define (ast-program? node) (and (pair? node) (eq? (car node) 'Program)))
    (define (ast-program-bindings node) (cadr node))
    (define (ast-program-body node) (caddr node))
    (define (ast-program-lifted node) (cadddr node))

    (define (make-ast-let bindings body) (list 'Let bindings body))
    (define (ast-let? node) (and (pair? node) (eq? (car node) 'Let)))
    (define (ast-let-bindings node) (cadr node))
    (define (ast-let-body node) (caddr node))

    (define (make-ast-letrec bindings body fvs) (list 'Letrec bindings body fvs))
    (define (ast-letrec? node) (and (pair? node) (eq? (car node) 'Letrec)))
    (define (ast-letrec-bindings node) (cadr node))
    (define (ast-letrec-body node) (caddr node))
    (define (ast-letrec-fvs node) (cadddr node))

    (define (make-ast-if test consequent alternate) (list 'If test consequent alternate))
    (define (ast-if? node) (and (pair? node) (eq? (car node) 'If)))
    (define (ast-if-test node) (cadr node))
    (define (ast-if-consequent node) (caddr node))
    (define (ast-if-alternate node) (cadddr node))

    (define (make-ast-setvar var val) (list 'SetVar var val))
    (define (ast-setvar? node) (and (pair? node) (eq? (car node) 'SetVar)))
    (define (ast-setvar-var node) (cadr node))
    (define (ast-setvar-val node) (caddr node))

    (define (make-ast-app proc args) (list 'App proc args))
    (define (ast-app? node) (and (pair? node) (eq? (car node) 'App)))
    (define (ast-app-proc node) (cadr node))
    (define (ast-app-args node) (caddr node))

    (define (make-ast-make-closure label env-args) (list 'MakeClosure label env-args))
    (define (ast-make-closure? node) (and (pair? node) (eq? (car node) 'MakeClosure)))
    (define (ast-make-closure-label node) (cadr node))
    (define (ast-make-closure-env-args node) (caddr node))

    (define (make-ast-closure-call proc args) (list 'ClosureCall proc args))
    (define (ast-closure-call? node) (and (pair? node) (eq? (car node) 'ClosureCall)))
    (define (ast-closure-call-proc node) (cadr node))
    (define (ast-closure-call-args node) (caddr node))

    (define (make-ast-var name) (list 'Var name))
    (define (ast-var? node) (and (pair? node) (eq? (car node) 'Var)))
    (define (ast-var-name node) (cadr node))

    ;; --- Mutated & SetVar Analysis ---
    (define (count-setvars ast)
      (let ((counts '()))
        (letrec ((add-count! (lambda (var)
                               (let ((pair (assq var counts)))
                                 (if pair
                                     (set-cdr! pair (+ (cdr pair) 1))
                                     (set! counts (cons (cons var 1) counts))))))
                 (rec (lambda (node)
                        (cond
                          ((not (pair? node)) #f)
                          (else
                           (let ((tag (car node)))
                             (cond
                               ((or (eq? tag 'Lit) (eq? tag 'Quote) (eq? tag 'LitSym) (eq? tag 'LitStr)) #f)
                               ((eq? tag 'SetVar)
                                (add-count! (cadr node))
                                (rec (caddr node)))
                               ((eq? tag 'Let)
                                (for-each (lambda (b) (rec (cadr b))) (cadr node))
                                (rec (caddr node)))
                               ((eq? tag 'Letrec)
                                (for-each (lambda (b) (rec (cadr b))) (cadr node))
                                (rec (caddr node)))
                               ((eq? tag 'Lambda)
                                (rec (caddr node)))
                               ((eq? tag 'LambdaRest)
                                (rec (cadddr node)))
                               ((eq? tag 'App)
                                (rec (cadr node))
                                (for-each rec (caddr node)))
                               (else
                                (rec (car node))
                                (rec (cdr node))))))))))
          (rec ast)
          counts)))

    (define (collect-mutated-vars ast . opt-globals)
      (let* ((globals (if (null? opt-globals) '() (car opt-globals)))
             (init-globals (if (and (pair? ast) (eq? (car ast) 'Program))
                               (filter (lambda (b)
                                         (and (pair? (cadr b))
                                              (not (eq? (car (cadr b)) 'Void))))
                                       (cadr ast))
                               '()))
             (init-global-names (map car init-globals))
             (counts (count-setvars ast)))
        (let loop ((entries counts) (mutated '()))
          (if (null? entries)
              mutated
              (let* ((entry (car entries))
                     (var (car entry))
                     (count (cdr entry))
                     (is-global? (memq var globals))
                     (has-init? (memq var init-global-names)))
                (if (or (and is-global? (if has-init? (> count 0) (> count 1)))
                        (and (not is-global?) (> count 0)))
                    (loop (cdr entries) (cons var mutated))
                    (loop (cdr entries) mutated)))))))

    ;; --- Free Variable Capture Analysis ---
    (define (collect-captured-vars ast)
      (let ((captured '()))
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
                  (rec (ast-lambda-label-body node)))
                 ((eq? tag 'LambdaRestLabel)
                  (rec (ast-lambda-rest-label-body node)))
                 (else
                  (for-each rec (cdr node))))))
            (else
             (rec (car node))
             (rec (cdr node)))))
        (rec ast)
        (remove-duplicates captured)))
  ))

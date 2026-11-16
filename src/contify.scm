(define-library (contify)
  (export contify-ast)
  (import (scheme base)
          (scheme cxr)
          (srfi 1)
          (srfi 69)
          (scheme write)
          (scheme16 stats)
          (scheme16 compat))
  (begin

    (define (begin-has-list-form? ast)
      (and (= (length ast) 2)
           (or (null? (cadr ast))
               (and (pair? (cadr ast))
                    (pair? (caadr ast))))))

    ;; Helper to build the reference/caller map.
    ;; Fills a hash table mapping sym -> list of (caller . tail?)
    (define (analyze-refs ast tail? caller acc-ht)
      (if (not (pair? ast))
          acc-ht
          (let ((tag (car ast)))
            (cond
              ((eq? tag 'Var)
               (let ((sym (cadr ast)))
                 (let ((curr (hash-table-ref/default acc-ht sym #f)))
                   (if curr
                       (hash-table-set! acc-ht sym (cons (cons caller #f) curr))
                       (hash-table-set! acc-ht sym (list (cons caller #f))))
                   acc-ht)))

              ((eq? tag 'SetVar)
               (let ((sym (cadr ast))
                     (val (caddr ast)))
                 (let ((curr (hash-table-ref/default acc-ht sym #f)))
                   (if curr
                       (hash-table-set! acc-ht sym (cons (cons caller #f) curr))
                       (hash-table-set! acc-ht sym (list (cons caller #f)))))
                 (analyze-refs val #f caller acc-ht)))

              ((eq? tag 'App)
               (let ((proc (cadr ast))
                     (args (caddr ast)))
                 (if (and tail? (pair? proc) (eq? (car proc) 'Var))
                     (let ((sym (cadr proc)))
                       (let ((curr (hash-table-ref/default acc-ht sym #f)))
                         (if curr
                             (hash-table-set! acc-ht sym (cons (cons caller #t) curr))
                             (hash-table-set! acc-ht sym (list (cons caller #t)))))
                       (for-each (lambda (x) (analyze-refs x #f caller acc-ht)) args)
                       acc-ht)
                     (begin
                       (analyze-refs proc #f caller acc-ht)
                       (for-each (lambda (x) (analyze-refs x #f caller acc-ht)) args)
                       acc-ht))))

              ((eq? tag 'Lambda)
               (let ((body (caddr ast)))
                 (analyze-refs body #t (next-lambda-id!) acc-ht)))

              ((eq? tag 'LambdaRest)
               (let ((body (cadddr ast)))
                 (analyze-refs body #t (next-lambda-id!) acc-ht)))

              ((eq? tag 'If)
               (let ((test (cadr ast))
                     (then-expr (caddr ast))
                     (else-expr (cadddr ast)))
                 (analyze-refs test #f caller acc-ht)
                 (analyze-refs then-expr tail? caller acc-ht)
                 (analyze-refs else-expr tail? caller acc-ht)
                 acc-ht))

              ((eq? tag 'Begin)
               (let ((exprs (if (begin-has-list-form? ast) (cadr ast) (cdr ast))))
                 (let loop ((es exprs))
                   (cond
                     ((null? es) acc-ht)
                     ((null? (cdr es))
                      (analyze-refs (car es) tail? caller acc-ht))
                     (else
                      (analyze-refs (car es) #f caller acc-ht)
                      (loop (cdr es)))))))

              ((eq? tag 'Let)
               (let ((bindings (cadr ast))
                     (body (caddr ast)))
                 (for-each (lambda (b) (analyze-refs (cadr b) #f caller acc-ht)) bindings)
                 (analyze-refs body tail? caller acc-ht)))

              ((eq? tag 'Program)
               (let ((bindings (cadr ast))
                     (body (caddr ast)))
                 (for-each (lambda (b) (analyze-refs (cadr b) #f caller acc-ht)) bindings)
                 (analyze-refs body tail? caller acc-ht)))

              ((eq? tag 'Letrec)
               (let ((bindings (cadr ast))
                     (body (caddr ast)))
                 (for-each (lambda (b)
                             (let ((var (car b))
                                   (val (cadr b)))
                               (cond
                                 ((eq? (car val) 'Lambda)
                                  (analyze-refs (caddr val) #t var acc-ht))
                                 ((eq? (car val) 'LambdaRest)
                                  (analyze-refs (cadddr val) #t var acc-ht))
                                 (else
                                  (analyze-refs val #f (gensym) acc-ht)))))
                           bindings)
                 (analyze-refs body tail? caller acc-ht)))

              (else
               (for-each (lambda (x) (analyze-refs x #f caller acc-ht)) (cdr ast))
               acc-ht)))))

    (define (partition-list pred lst)
      (let loop ((xs lst) (kept '()) (removed '()))
        (if (null? xs)
            (list (reverse kept) (reverse removed))
            (let ((x (car xs)))
              (if (pred x)
                  (loop (cdr xs) (cons x kept) removed)
                  (loop (cdr xs) kept (cons x removed)))))))

    (define (collect-letrec-bindings ast)
      (let ((acc '()))
        (define (rec node)
          (if (pair? node)
              (let ((tag (car node)))
                (cond
                  ((eq? tag 'Letrec)
                   (let ((bindings (cadr node))
                         (body (caddr node)))
                     (for-each (lambda (x)
                                 (if (and (pair? (cadr x))
                                          (memq (caadr x) '(Lambda LambdaRest)))
                                     (set! acc (cons (car x) acc))
                                     #f))
                               bindings)
                     (for-each (lambda (x) (rec (cadr x))) bindings)
                     (rec body)))
                  (else
                   (for-each rec (cdr node)))))))
        (rec ast)
        (reverse acc)))

    (define global-refs-box (list #f))
    (define lambda-counter-box (list 0))
    (define (next-lambda-id!)
      (set-car! lambda-counter-box (+ (car lambda-counter-box) 1))
      (string->symbol (string-append "lambda_" (number->string (car lambda-counter-box)))))

    ;; AST transformer
    (define (transform-ast ast tail? parent contified-vars)
      (cond
        ((not (pair? ast)) ast)
        (else
         (let ((tag (car ast)))
           (cond
             ((eq? tag 'Letrec)
              (let* ((bindings (cadr ast))
                     (body (caddr ast))
                     ;; Analyze bindings to find which ones can be contified
                     (refs (car global-refs-box))
                     (candidates (collect-letrec-bindings ast))
                     (contified-syms
                      (letrec ((loop (lambda (cands)
                                       (let* ((partitioned
                                               (partition-list
                                                (lambda (v)
                                                  (let ((ref-list (hash-table-ref/default refs v #f)))
                                                    (if (not ref-list)
                                                        #f
                                                        (and (any (lambda (ref) (memq (car ref) cands)) ref-list)
                                                             (every (lambda (ref) (cdr ref)) ref-list)
                                                             (every (lambda (ref)
                                                                      (let ((caller (car ref)))
                                                                        (or (eq? caller 'top)
                                                                            (eq? caller parent)
                                                                            (memq caller contified-vars)
                                                                            (memq caller cands))))
                                                                   ref-list)))))
                                                cands))
                                             (kept (car partitioned))
                                             (removed (cadr partitioned)))
                                         (if (null? removed)
                                             kept
                                             (loop kept))))))
                        (let ((res (loop candidates)))
                          (when (stats-enabled?)
                            (for-each (lambda (_) (stats-increment-contified!)) res))
                          res)))
                     (new-contified (append contified-syms contified-vars)))
                (letrec ((trans-bindings
                          (lambda (bs)
                            (if (null? bs)
                                '()
                                (let* ((b (car bs))
                                       (sym (car b))
                                       (val (cadr b)))
                                  (if (or (memq sym contified-syms) (memq sym contified-vars))
                                      ;; Transform Lambda to JoinLabel
                                      (let ((lbl (gensym)))
                                        (cond
                                          ((eq? (car val) 'Lambda)
                                           (cons (list sym (list 'JoinLabel lbl (cadr val) (transform-ast (caddr val) #t parent new-contified)))
                                                 (trans-bindings (cdr bs))))
                                          ((eq? (car val) 'LambdaRest)
                                           (cons (list sym (list 'JoinLabel lbl (append (cadr val) (list (caddr val))) (transform-ast (cadddr val) #t parent new-contified)))
                                                 (trans-bindings (cdr bs))))))
                                      ;; Keep as normal binding
                                      (cons (list sym
                                                  (cond
                                                     ((eq? (car val) 'Lambda)
                                                      (cons 'Lambda
                                                            (cons (cadr val)
                                                                  (cons (transform-ast (caddr val) #t sym new-contified)
                                                                        (cdddr val)))))
                                                     ((eq? (car val) 'LambdaRest)
                                                      (cons 'LambdaRest
                                                            (cons (cadr val)
                                                                  (cons (caddr val)
                                                                        (cons (transform-ast (cadddr val) #t sym new-contified)
                                                                              (cddddr val))))))
                                                    (else
                                                     (transform-ast val #t sym new-contified))))
                                            (trans-bindings (cdr bs)))))))))
                  (list 'Letrec
                        (trans-bindings bindings)
                        (transform-ast body tail? parent new-contified)))))

             ((eq? tag 'App)
              (let ((proc (cadr ast))
                    (args (caddr ast)))
                (if (and tail? (pair? proc) (eq? (car proc) 'Var) (memq (cadr proc) contified-vars))
                    ;; Transform tail-call App to Jump!
                    (list 'Jump
                          (list 'Var (cadr proc))
                          (map (lambda (a) (transform-ast a #f parent contified-vars)) args))
                    ;; Normal App
                    (list 'App
                          (transform-ast proc #f parent contified-vars)
                          (map (lambda (a) (transform-ast a #f parent contified-vars)) args)))))

             ((eq? tag 'Lambda)
              (cons 'Lambda
                    (cons (cadr ast)
                          (cons (transform-ast (caddr ast) #t (next-lambda-id!) '())
                                (cdddr ast)))))

             ((eq? tag 'LambdaRest)
              (cons 'LambdaRest
                    (cons (cadr ast)
                          (cons (caddr ast)
                                (cons (transform-ast (cadddr ast) #t (next-lambda-id!) '())
                                      (cddddr ast))))))

             ((eq? tag 'If)
              (list 'If
                    (transform-ast (cadr ast) #f parent contified-vars)
                    (transform-ast (caddr ast) tail? parent contified-vars)
                    (transform-ast (cadddr ast) tail? parent contified-vars)))

             ((eq? tag 'Begin)
              (letrec ((loop (lambda (es)
                               (cond
                                 ((null? es) '())
                                 ((null? (cdr es))
                                  (list (transform-ast (car es) tail? parent contified-vars)))
                                 (else
                                  (cons (transform-ast (car es) #f parent contified-vars)
                                        (loop (cdr es))))))))
                (if (begin-has-list-form? ast)
                    (list 'Begin (loop (cadr ast)))
                    (cons 'Begin (loop (cdr ast))))))

             ((eq? tag 'Let)
              (list 'Let
                    (map (lambda (b) (list (car b) (transform-ast (cadr b) #f parent contified-vars))) (cadr ast))
                    (transform-ast (caddr ast) tail? parent contified-vars)))

             ((eq? tag 'Program)
              (list 'Program
                    (map (lambda (b) (list (car b) (transform-ast (cadr b) #f parent contified-vars))) (cadr ast))
                    (transform-ast (caddr ast) tail? parent contified-vars)))

             (else
              ;; Default recursive map for other tags
              (cons tag
                    (map (lambda (e) (transform-ast e #f parent contified-vars)) (cdr ast)))))))))

    (define (contify-ast ast)
      (set-car! lambda-counter-box 0)
      (let ((ht (make-hash-table eq?)))
        (analyze-refs ast #t 'top ht)
        (set-car! global-refs-box ht))
      (set-car! lambda-counter-box 0)
      (transform-ast ast #t 'top '()))))


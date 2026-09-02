;;; Scheme16 Loop-Invariant Code Motion (LICM)
(define-library (licm)
  (export licm-ast
          loop-has-hoisted-invariant?)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (srfi 1)
          (srfi 69)
          (scheme16 stats)
          (scheme16 compat))
  (begin

    (define (pure-operator? tag)
      (memq tag '(Plus Minus Times Div FlPlus FlMinus FlTimes FlDiv
                  Equal Less Greater LessEqual GreaterEqual
                  FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual
                  Eq VectorLength BytevectorLength StringLength
                  Char->Integer Integer->Char)))

    (define (extract-free-vars node)
      (let ((vars '()))
        (letrec ((walk (lambda (n)
                         (when (pair? n)
                           (if (eq? (car n) 'Var)
                               (set! vars (cons (cadr n) vars))
                               (for-each walk (cdr n)))))))
          (walk node)
          (reverse vars))))

    (define (collect-loop-defined-vars node)
      (let ((vars '()))
        (define (walk n)
          (when (pair? n)
            (let ((tag (car n)))
              (case tag
                ((Let Letrec)
                 (let ((bindings (cadr n))
                       (body (caddr node)))
                   (for-each (lambda (b) (set! vars (cons (car b) vars))) bindings)
                   (for-each (lambda (b) (walk (cadr b))) bindings)
                   (walk (caddr n))))
                ((SetVar)
                 (set! vars (cons (cadr n) vars))
                 (walk (caddr n)))
                (else
                 (for-each walk (cdr n)))))))
        (walk node)
        vars))

    (define (loop-has-hoisted-invariant? ast)
      (if (not (pair? ast))
          #f
          (if (and (eq? (car ast) 'Let)
                   (pair? (cadr ast))
                   (or (and (pair? (caddr ast)) (eq? (car (caddr ast)) 'Letrec))
                       (and (pair? (caddr ast)) (eq? (car (caddr ast)) 'JoinLabel)))
                   (any (lambda (b) (and (pair? (cadr b)) (pure-operator? (car (cadr b))))) (cadr ast)))
              #t
              (let loop ((lst (cdr ast)))
                (cond
                  ((null? lst) #f)
                  ((pair? (car lst))
                   (or (loop-has-hoisted-invariant? (car lst))
                       (loop (cdr lst))))
                  (else
                   (loop (cdr lst))))))))

    ;; Transform AST by hoisting loop invariants
    (define (licm-ast ast)

      (define (transform-loop-body body loop-params)
        (let* ((loop-defined (append loop-params (collect-loop-defined-vars body)))
               (hoisted '()))

          (define (invariant? expr)
            (and (pair? expr)
                 (pure-operator? (car expr))
                 (let ((fvs (extract-free-vars expr)))
                   (and (pair? fvs)
                        (every (lambda (v) (not (memq v loop-defined))) fvs)))))

          (define (rewrite-expr n)
            (if (not (pair? n))
                n
                (let ((tag (car n)))
                  (cond
                    ;; If this expression is invariant and non-trivial
                    ((invariant? n)
                     (when (stats-enabled?) (stats-increment-licm-hoisted!))
                     (let ((inv-var (gensym "licm")))
                       (set! hoisted (cons (list inv-var n) hoisted))
                       (list 'Var inv-var)))

                    ((eq? tag 'App)
                     (list 'App (rewrite-expr (cadr n)) (map rewrite-expr (caddr n))))

                    ((eq? tag 'Jump)
                     (list 'Jump (rewrite-expr (cadr n)) (map rewrite-expr (caddr n))))

                    ((eq? tag 'If)
                     (list 'If
                           (rewrite-expr (cadr n))
                           (rewrite-expr (caddr n))
                           (rewrite-expr (cadddr n))))

                    ((eq? tag 'Let)
                     (list 'Let
                           (map (lambda (b) (list (car b) (rewrite-expr (cadr b)))) (cadr n))
                           (rewrite-expr (caddr n))))

                    ((eq? tag 'Begin)
                     (let ((exprs (if (list? (cadr n)) (cadr n) (cdr n))))
                       (cons 'Begin (list (map rewrite-expr exprs)))))

                    ((eq? tag 'JoinLabel)
                     (let ((lbl (cadr n))
                           (params (caddr n))
                           (inner-body (cadddr n)))
                       (let-values (((opt-body inner-hoisted)
                                     (transform-loop-body inner-body params)))
                         (set! hoisted (append hoisted inner-hoisted))
                         (list 'JoinLabel lbl params opt-body))))

                    (else
                     (cons tag (map rewrite-expr (cdr n))))))))

          (let ((opt-body (rewrite-expr body)))
            (values opt-body (reverse hoisted)))))

      (define (walk-ast node)
        (if (not (pair? node))
            node
            (let ((tag (car node)))
              (case tag
                ((Letrec)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (let ((has-join?
                          (any (lambda (b)
                                 (and (pair? (cadr b))
                                      (eq? (car (cadr b)) 'JoinLabel)))
                               bindings)))
                     (if has-join?
                         (let* ((all-hoisted '())
                                (new-bindings
                                 (map (lambda (b)
                                        (let ((var (car b))
                                              (val (cadr b)))
                                          (if (and (pair? val) (eq? (car val) 'JoinLabel))
                                              (let ((lbl (cadr val))
                                                    (params (caddr val))
                                                    (lbody (cadddr val)))
                                                (let-values (((opt-lbody hoisted)
                                                              (transform-loop-body lbody params)))
                                                  (set! all-hoisted (append all-hoisted hoisted))
                                                  (list var (list 'JoinLabel lbl params opt-lbody))))
                                              (list var (walk-ast val)))))
                                      bindings))
                                (new-letrec (list 'Letrec new-bindings (walk-ast body))))
                           (if (null? all-hoisted)
                               new-letrec
                               (list 'Let all-hoisted new-letrec)))
                         (list 'Letrec
                               (map (lambda (b) (list (car b) (walk-ast (cadr b)))) bindings)
                               (walk-ast body))))))

                ((JoinLabel)
                 (let ((lbl (cadr node))
                       (params (caddr node))
                       (body (cadddr node)))
                   (let-values (((opt-body hoisted)
                                 (transform-loop-body body params)))
                     (list 'JoinLabel lbl params (walk-ast opt-body)))))

                ((App)
                 (list 'App (walk-ast (cadr node)) (map walk-ast (caddr node))))

                ((Jump)
                 (list 'Jump (walk-ast (cadr node)) (map walk-ast (caddr node))))

                ((If)
                 (list 'If (walk-ast (cadr node)) (walk-ast (caddr node)) (walk-ast (cadddr node))))

                ((Let)
                 (list 'Let
                       (map (lambda (b) (list (car b) (walk-ast (cadr b)))) (cadr node))
                       (walk-ast (caddr node))))

                (else
                 (cons tag (map walk-ast (cdr node))))))))

      (walk-ast ast))))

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
          (scheme16 ast-utils)
          (scheme16 compat))
  (begin

    (define (pure-operator? tag)
      (memq tag '(Plus Minus Times FlPlus FlMinus FlTimes
                  Equal Less Greater LessEqual GreaterEqual
                  FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual
                  Eq VectorLength BytevectorLength StringLength
                  CharToInteger IntegerToChar
                  Char->Integer Integer->Char)))

    (define (ast-children node)
      (if (not (pair? node))
          '()
          (case (car node)
            ((Program)
             (append (map cadr (cadr node)) (list (caddr node))))
            ((Begin)
             (if (and (pair? (cdr node)) (pair? (cadr node)) (not (symbol? (caadr node))))
                 (cadr node)
                 (cdr node)))
            ((Let Letrec)
             (append (map cadr (cadr node)) (list (caddr node))))
            ((Lambda)
             (list (caddr node)))
            ((LambdaRest)
             (list (cadddr node)))
            ((JoinLabel)
             (list (cadddr node)))
            ((App Jump)
             (cons (cadr node) (caddr node)))
            ((If)
             (list (cadr node) (caddr node) (cadddr node)))
            ((SetVar)
             (list (caddr node)))
            (else
             (if (memq (car node) '(Int Flonum Bool Char LitStr LitSym LitBytevector LitVector Null Void Var))
                 '()
                 (cdr node))))))

    (define (extract-free-vars node)
      (let ((vars '()))
        (letrec ((walk (lambda (n)
                         (when (pair? n)
                           (if (eq? (car n) 'Var)
                               (set! vars (cons (cadr n) vars))
                               (for-each walk (ast-children n)))))))
          (walk node)
          (reverse vars))))

    (define (collect-loop-defined-vars node)
      (let ((vars '()))
        (define (walk n)
          (when (pair? n)
            (let ((tag (car n)))
              (case tag
                ((Let Letrec)
                 (for-each (lambda (b) (set! vars (cons (car b) vars))) (cadr n)))
                ((Lambda)
                 (let ((params (cadr n)))
                   (for-each (lambda (p) (set! vars (cons p vars)))
                             (if (pair? params) params (if (null? params) '() (list params))))))
                ((LambdaRest)
                 (let ((params (cadr n))
                       (rest (caddr n)))
                   (for-each (lambda (p) (set! vars (cons p vars))) params)
                   (set! vars (cons rest vars))))
                ((JoinLabel)
                 (let ((params (caddr n)))
                   (for-each (lambda (p) (set! vars (cons p vars))) params)))
                ((SetVar)
                 (set! vars (cons (cadr n) vars))))
              (for-each walk (ast-children n)))))
        (walk node)
        vars))

    (define (pure-invariant-expr? n loop-defined mutated-vars)
      (cond
        ((not (pair? n)) #f)
        ((memq (car n) '(Int Flonum Bool Char LitStr LitSym LitBytevector LitVector Null Void))
         #t)
        ((eq? (car n) 'Var)
         (let ((v (cadr n)))
           (and (not (memq v loop-defined))
                (not (memq v mutated-vars)))))
        ((pure-operator? (car n))
         (every (lambda (child) (pure-invariant-expr? child loop-defined mutated-vars)) (cdr n)))
        (else #f)))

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
      (let* ((globals (if (and (pair? ast) (eq? (car ast) 'Program))
                          (map (lambda (x) (car x)) (cadr ast))
                          '()))
             (mutated-vars (collect-mutated-vars ast globals)))

        (define (transform-loop-body body loop-params)
          (let* ((loop-defined (append loop-params (collect-loop-defined-vars body)))
                 (hoisted '()))

            (define (invariant? expr)
              (and (pair? expr)
                   (pure-operator? (car expr))
                   (pure-invariant-expr? expr loop-defined mutated-vars)
                   (pair? (extract-free-vars expr))))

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

                    ((memq tag '(Lambda LambdaRest Letrec))
                     ;; Do not hoist from inside lambda bodies or nested letrecs out to this loop's pre-header
                     (walk-ast n))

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

                    ((eq? tag 'SetVar)
                     (list 'SetVar (cadr n) (rewrite-expr (caddr n))))

                    ((eq? tag 'Begin)
                     (let* ((wrapped? (and (pair? (cdr n)) (pair? (cadr n)) (not (symbol? (caadr n)))))
                            (exprs (if wrapped? (cadr n) (cdr n)))
                            (new-exprs (map rewrite-expr exprs)))
                       (if wrapped?
                           (list 'Begin new-exprs)
                           (cons 'Begin new-exprs))))

                    (else
                     (cons tag (map rewrite-expr (cdr n))))))))

          (let ((opt-body (rewrite-expr body)))
            (values opt-body (reverse hoisted)))))

      (define (walk-ast node)
        (if (not (pair? node))
            node
            (let ((tag (car node)))
              (case tag
                ((Program)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (list 'Program
                         (map (lambda (b) (list (car b) (walk-ast (cadr b)))) bindings)
                         (walk-ast body))))

                ((Letrec)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (let ((has-join?
                          (any (lambda (b)
                                 (and (pair? (cadr b))
                                      (eq? (car (cadr b)) 'JoinLabel)))
                               bindings)))
                     (if has-join?
                         (let* ((letrec-bound (map car bindings))
                                (all-hoisted '())
                                (new-bindings
                                 (map (lambda (b)
                                        (let ((var (car b))
                                              (val (cadr b)))
                                          (if (and (pair? val) (eq? (car val) 'JoinLabel))
                                              (let ((lbl (cadr val))
                                                    (params (caddr val))
                                                    (lbody (cadddr val)))
                                                (let-values (((opt-lbody hoisted)
                                                              (transform-loop-body lbody (append params letrec-bound))))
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

                ((Lambda)
                 (cons 'Lambda (cons (cadr node) (cons (walk-ast (caddr node)) (cdddr node)))))

                ((LambdaRest)
                 (cons 'LambdaRest (cons (cadr node) (cons (caddr node) (cons (walk-ast (cadddr node)) (cddddr node))))))

                ((JoinLabel)
                 (list 'JoinLabel (cadr node) (caddr node) (walk-ast (cadddr node))))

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

                ((SetVar)
                 (list 'SetVar (cadr node) (walk-ast (caddr node))))

                ((Begin)
                 (let* ((wrapped? (and (pair? (cdr node)) (pair? (cadr node)) (not (symbol? (caadr node)))))
                        (exprs (if wrapped? (cadr node) (cdr node)))
                        (new-exprs (map walk-ast exprs)))
                   (if wrapped?
                       (list 'Begin new-exprs)
                       (cons 'Begin new-exprs))))

                (else
                 (cons tag (map walk-ast (cdr node))))))))

      (walk-ast ast)))))

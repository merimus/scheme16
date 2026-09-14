(define-library (anf)
  (export ast->anf)
  (import (scheme base)
          (scheme cxr)
          (srfi 1)
          (scheme16 compat)
          (scheme16 ast-utils))
  (begin
    (define (normalize-name expr k)
      (cond
        ((ast-atom? expr) (k expr))
        (else
         (let ((norm (normalize expr))
               (tmp (gensym)))
           `(Let ((,tmp ,norm))
              ,(k `(Var ,tmp)))))))

    (define (normalize-name-list exprs k)
      (cond
        ((null? exprs) (k '()))
        (else
         (normalize-name (car exprs)
                         (lambda (atom-car)
                           (normalize-name-list (cdr exprs)
                                                (lambda (atom-cdr)
                                                  (k (cons atom-car atom-cdr)))))))))

    (define (normalize-comparison expr k)
      (cond
        ((not (pair? expr)) (normalize-name expr k))
        (else
         (let ((tag (car expr)))
           (cond
             ((memq tag '(Less Greater LessEqual GreaterEqual Equal Eq FlLess FlGreater FlLessEqual FlGreaterEqual FlEqual))
              (normalize-name (cadr expr)
                              (lambda (a1)
                                (normalize-name (caddr expr)
                                                (lambda (a2)
                                                  (k `(,tag ,a1 ,a2)))))))
             ((memq tag '(NullP IntegerP CharP))
              (normalize-name (cadr expr)
                              (lambda (a1)
                                (k `(,tag ,a1)))))
             ((eq? tag 'Not)
              (normalize-comparison (cadr expr)
                                    (lambda (sub)
                                      (k `(Not ,sub)))))
             (else
              (normalize-name expr k)))))))

    (define (normalize expr)
      (cond
        ((not (pair? expr)) expr)
        (else
         (let ((tag (car expr)))
           (cond
             ;; Pure constants and variables are already Atoms
             ((memq tag '(Int Flonum Char Bool LitStr LitSym Var Null Void))
              expr)

             ((eq? tag 'Program)
              (let ((bindings (cadr expr))
                    (body (caddr expr)))
                `(Program ,(map (lambda (b) (list (car b) (normalize (cadr b)))) bindings)
                          ,(normalize body))))

             ((eq? tag 'Begin)
              (let ((exprs (if (and (pair? (cdr expr)) (pair? (cadr expr)) (not (symbol? (caadr expr))))
                               (cadr expr)
                               (cdr expr))))
                (cons 'Begin (map normalize exprs))))

             ((eq? tag 'SetVar)
              (let ((sym (cadr expr))
                    (val (caddr expr)))
                (if (and (pair? val) (memq (car val) '(Lambda LambdaRest MakeClosure)))
                    `(SetVar ,sym ,(normalize val))
                    (normalize-name val
                                    (lambda (atom-val)
                                      `(SetVar ,sym ,atom-val))))))

             ;; Conditional If
             ((eq? tag 'If)
              (let ((test (cadr expr))
                    (consequent (caddr expr))
                    (alternate (cadddr expr)))
                (normalize-comparison test
                                      (lambda (norm-test)
                                        `(If ,norm-test 
                                             ,(normalize consequent) 
                                             ,(normalize alternate))))))

             ;; Lambda
             ((eq? tag 'Lambda)
              (let ((args (cadr expr))
                    (body (caddr expr))
                    (rest (cdddr expr)))
                ;; In core AST, Lambda has more fields (fvs, word-count, escaping?)
                ;; Preserve any trailing fields
                `(Lambda ,args ,(normalize body) ,@rest)))

             ;; LambdaRest
             ((eq? tag 'LambdaRest)
              (let ((fixed (cadr expr))
                    (rest-arg (caddr expr))
                    (body (cadddr expr))
                    (rest (cddddr expr)))
                `(LambdaRest ,fixed ,rest-arg ,(normalize body) ,@rest)))

             ((eq? tag 'JoinLabel)
              (let ((lbl (cadr expr))
                    (params (caddr expr))
                    (body (cadddr expr)))
                `(JoinLabel ,lbl ,params ,(normalize body))))

             ((eq? tag 'Jump)
              (let ((lbl (cadr expr))
                    (args (caddr expr)))
                (normalize-name-list args
                                     (lambda (atom-args)
                                       `(Jump ,lbl ,atom-args)))))

             ;; Let
             ((eq? tag 'Let)
              (let ((bindings (cadr expr))
                    (body (caddr expr)))
                (let ((norm-bindings (map (lambda (b)
                                            (list (car b) (normalize (cadr b))))
                                          bindings)))
                  `(Let ,norm-bindings ,(normalize body)))))

             ;; Letrec
             ((eq? tag 'Letrec)
              (let ((bindings (cadr expr))
                    (body (caddr expr))
                    (rest (cdddr expr)))
                ;; Letrec may have a trailing free-variables field
                (let ((norm-bindings (map (lambda (b)
                                            (list (car b) (normalize (cadr b))))
                                          bindings)))
                  `(Letrec ,norm-bindings ,(normalize body) ,@rest))))

             ;; App
             ((eq? tag 'App)
              (let ((proc (cadr expr))
                    (args (caddr expr)))
                (normalize-name proc
                                (lambda (atom-proc)
                                  (normalize-name-list args
                                                       (lambda (atom-args)
                                                         `(App ,atom-proc ,atom-args)))))))

             ;; Primitive Ops and leaves with 0 arguments (like Gensym, CommandLine, etc.)
             (else
              (let ((args (cdr expr)))
                (normalize-name-list args
                                     (lambda (atom-args)
                                       (cons tag atom-args))))))))))

    (define (ast->anf ast)
      (normalize ast))
  ))

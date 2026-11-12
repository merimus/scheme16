(define-library (scheme case-lambda)
  (export case-lambda)
  (cond-expand
    (freestanding)
    (else (import (scheme base))))
  (begin
    (define-syntax case-lambda-clause-matches?
      (syntax-rules ()
        ((_ () args)
         (null? args))
        ((_ (x . y) args)
         (and (pair? args)
              (case-lambda-clause-matches? y (cdr args))))
        ((_ rest args)
         #t)))

    (define-syntax case-lambda-clause-bind
      (syntax-rules ()
        ((_ () args body)
         body)
        ((_ (x . y) args body)
         (let ((x (car args)))
           (case-lambda-clause-bind y (cdr args) body)))
        ((_ rest args body)
         (let ((rest args))
           body))))

    (define-syntax case-lambda
      (syntax-rules ()
        ((case-lambda (formals body1 body2 ...) ...)
         (lambda args-passed
           (cond
             ((case-lambda-clause-matches? formals args-passed)
              (case-lambda-clause-bind formals args-passed (begin body1 body2 ...)))
             ...
             (else (error "case-lambda: arity mismatch")))))))))

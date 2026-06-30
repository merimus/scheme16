(define-library (scheme16 ast-utils)
  (export ast-atom? ast-leaf-tag? remove-duplicates lambda-free-vars)
  (import (scheme base))
  (begin
    (define ast-leaf-tags '(Int Flonum Char Bool LitStr LitSym Var Null Void))

    (define (ast-leaf-tag? tag)
      (if (memq tag ast-leaf-tags) #t #f))

    (define (ast-atom? expr)
      (and (pair? expr)
           (ast-leaf-tag? (car expr))))

    (define (remove-duplicates lst)
      (cond
        ((null? lst) '())
        ((memq (car lst) (cdr lst)) (remove-duplicates (cdr lst)))
        (else (cons (car lst) (remove-duplicates (cdr lst))))))

    (define (lambda-free-vars expr)
      (if (eq? (car expr) 'Lambda)
          (list-ref expr 3)
          (list-ref expr 4)))
  ))

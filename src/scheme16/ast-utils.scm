(define-library (scheme16 ast-utils)
  (export ast-atom? ast-leaf-tag? remove-duplicates lambda-free-vars)
  (import (scheme base)
          (srfi 69))
  (begin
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

    (define (lambda-free-vars expr)
      (if (eq? (car expr) 'Lambda)
          (list-ref expr 3)
          (list-ref expr 4)))
  ))


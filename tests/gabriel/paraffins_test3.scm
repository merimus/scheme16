(import (scheme base) (scheme write))

(define (run n)
  (let* ((n/2 (quotient n 2))
         (radicals (make-vector (+ n/2 1) '(H))))
    (define (rads-of-size i)
      (let loop1 ((ps '(#(0 0 0))) (lst '()))
        (if (null? ps)
            lst
            (let* ((p (car ps))
                   (nc1 (vector-ref p 0)))
              (let loop2 ((rads1 (vector-ref radicals nc1))
                          (lst (loop1 (cdr ps) lst)))
                (if (null? rads1)
                    lst
                    (cons (vector 'C (car rads1))
                          (loop2 (cdr rads1) lst))))))))
    (vector-set! radicals 0 '(C))
    (write (rads-of-size 1))
    (newline)))

(run 4)

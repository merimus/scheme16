(import (scheme base) (scheme write))

(define (run)
  (let loop1 ((i 0) (res '()))
    (if (>= i 3)
        res
        (let loop2 ((j 0) (inner res))
          (if (>= j 3)
              (loop1 (+ i 1) inner)
              (loop2 (+ j 1) (cons (vector i j) inner)))))))

(write (run))
(newline)

(import (scheme base))

(define (test-string str . args)
  (letrec ((loop (lambda (i)
                   (if (< i 10)
                       (loop (+ i 1))
                       #f))))
    (loop 0)))

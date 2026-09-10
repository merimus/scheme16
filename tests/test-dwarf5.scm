(import (scheme base)
        (scheme write))

(define (inner-step x y)
  (if (<= y 0)
      x
      (inner-step (+ x 1) (- y 1))))

(define (outer-step n)
  (inner-step 10 n))

(display (outer-step 5))
(newline)

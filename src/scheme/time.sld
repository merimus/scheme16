(define-library (scheme time)
  (export current-second current-jiffy jiffies-per-second)
  (import (scheme base))
  (begin
    (define (current-second) (%current-second))
    (define (current-jiffy) (%current-jiffy))
    (define (jiffies-per-second) 1000000)))

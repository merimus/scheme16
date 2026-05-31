(define-library (scheme read)
  (export read)
  (import (scheme base))
  (begin
    (define (read) (read-datum))))

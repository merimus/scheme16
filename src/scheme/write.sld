(define-library (scheme write)
  (export write
          write-shared
          write-simple
          display)
  (import (scheme base))
  (begin
    (define (write-shared x) (write x))
    (define (write-simple x) (write x))))

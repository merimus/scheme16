(import (scheme base)
        (scheme write))

(define-c-export (my_exported_add (x i64) (y i64)) -> i64
  (+ x y))

(define (main)
  (display (my_exported_add 100 200))
  (newline))

(main)

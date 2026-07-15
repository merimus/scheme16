(import (scheme base)
        (scheme write)
        (srfi 13))

(define (main)
  (if (and (string-prefix? "hello" "hello world")
           (string-suffix? "world" "hello world")
           (equal? (string-split "a.b.c" ".") '("a" "b" "c")))
      (write-string "PASS: srfi-13 compatibility forwarding\n")
      (error "FAIL: srfi-13 compatibility forwarding")))

(main)

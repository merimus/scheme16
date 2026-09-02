(import (scheme base) (scheme write))

(define (foo x)
  (if (= x 0)
      0
      (foo (- x 1))))

(let ((res (foo 1000)))
  (if (= res 0)
      (begin (display "PASS: foo 1000\n") (flush-output-port (current-output-port)))
      (error "foo failed" res)))

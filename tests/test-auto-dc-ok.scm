(import (scheme base) (scheme write))

(display "Starting auto-dc-ok test...") (newline)
(define res
  (call/cc
   (lambda (exit)
     (let loop ((i 0))
       (if (= i 5)
           (exit 99)
           (loop (+ i 1)))))))

(display "Result: ") (write res) (newline)

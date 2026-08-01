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

(define (helper-exit k val)
  (k (+ val 10)))

(define res2
  (call-with-current-continuation
   (lambda (k)
     (helper-exit k 32))))

(display "Result2: ") (write res2) (newline)

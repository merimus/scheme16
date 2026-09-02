(import (scheme base) (scheme write))

(define (test-loop n)
  (letrec ((loop (lambda (i acc)
                   (if (> i n)
                       acc
                       (loop (+ i 1) (+ acc (* i 2)))))))
    (loop 0 0)))

(let ((res (test-loop 1000)))
  (if (= res 1001000)
      (begin (display "PASS: loop type inference\n") (flush-output-port (current-output-port)))
      (error "loop failed" res)))

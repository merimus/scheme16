(import (scheme base)
        (scheme write))

(define-syntax time
  (syntax-rules ()
    ((time expr)
     (let ((res expr))
       (display "Benchmark Result: ")
       (write res)
       (newline)
       res))))

(define (ctak x y z)
  (call-with-downward-continuation
   (lambda (k)
     (ctak-aux k x y z))))

(define (ctak-aux k x y z)
  (if (not (< y x))
      (k z)
      (call-with-downward-continuation
       (lambda (k1)
         (ctak-aux k
                   (call-with-downward-continuation
                    (lambda (k2)
                      (ctak-aux k2 (- x 1) y z)))
                   (call-with-downward-continuation
                    (lambda (k3)
                      (ctak-aux k3 (- y 1) z x)))
                   (call-with-downward-continuation
                    (lambda (k4)
                      (ctak-aux k1 (- z 1) x y))))))))

(time (let loop ((n 10) (v 0))
        (if (zero? n)
            v
            (loop (- n 1) (ctak 18 12 6)))))

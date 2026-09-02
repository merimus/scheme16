(import (scheme base) (scheme write))

(let ((c1 (make-rectangular 1.5 2.5))
      (c2 (make-rectangular 3.0 -1.0)))
  ;; Test +
  (let ((sum (+ c1 c2)))
    (if (not (and (= (real-part sum) 4.5)
                  (= (imag-part sum) 1.5)))
        (error "complex + failed" sum)))
  ;; Test -
  (let ((diff (- c1 c2)))
    (if (not (and (= (real-part diff) -1.5)
                  (= (imag-part diff) 3.5)))
        (error "complex - failed" diff)))
  ;; Test *
  ;; (1.5 + 2.5i) * (3.0 - 1.0i) = (1.5*3 - 2.5*(-1)) + (1.5*(-1) + 2.5*3)i
  ;; = (4.5 + 2.5) + (-1.5 + 7.5)i = 7.0 + 6.0i
  (let ((prod (* c1 c2)))
    (if (not (and (= (real-part prod) 7.0)
                  (= (imag-part prod) 6.0)))
        (error "complex * failed" prod)))
  ;; Test scalar *
  (let ((s (* c1 2.0)))
    (if (not (and (= (real-part s) 3.0)
                  (= (imag-part s) 5.0)))
        (error "complex scalar * failed" s)))
  ;; Test loop
  (let loop ((z c1) (n 0))
    (if (< n 100)
        (loop (+ (* z 0.5) c2) (+ n 1))
        (begin
          (display "PASS: fast complex test\n")
          (flush-output-port (current-output-port))))))

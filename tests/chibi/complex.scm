;; R7RS Complex Operations Compliance Tests
(test-begin "complex operations")

;; Helper to test floats with tolerance
(define (approx-equal? a b)
  (< (abs (- a b)) 1e-5))

;; 1. Rectangular construction and parts
(let ((z (make-rectangular 3 4)))
  (test-assert "complex? on complex" (complex? z))
  (test-assert "complex? on integer" (complex? 42))
  (test-assert "complex? on real" (complex? 3.14))
  
  (test-equal "real-part basic" 3 (real-part z))
  (test-equal "imag-part basic" 4 (imag-part z))
  (test-assert "magnitude basic" (approx-equal? 5.0 (magnitude z)))
  (test-assert "angle basic" (approx-equal? 0.927295 (angle z)))) ; atan(4/3) = 0.927295

;; 2. Polar construction and parts
(let ((z (make-polar 5.0 0.927295218)))
  (test-assert "real-part from polar" (approx-equal? 3.0 (real-part z)))
  (test-assert "imag-part from polar" (approx-equal? 4.0 (imag-part z)))
  (test-assert "magnitude from polar" (approx-equal? 5.0 (magnitude z)))
  (test-assert "angle from polar" (approx-equal? 0.927295 (angle z))))

;; 3. Exactness propagation and coercion
(let ((z1 (make-rectangular 1.0 2.0))
      (z2 (make-rectangular 1 2)))
  (test-assert "real-part float" (flonum? (real-part z1)))
  (test-assert "real-part int" (integer? (real-part z2))))

;; 4. Complex Arithmetic (+, -, *, /)
(let ((c1 (make-rectangular 1.0 2.0))
      (c2 (make-rectangular 3.0 4.0)))
  ;; Addition
  (let ((sum (+ c1 c2)))
    (test-assert "c+c real" (approx-equal? 4.0 (real-part sum)))
    (test-assert "c+c imag" (approx-equal? 6.0 (imag-part sum))))
  (let ((sum (+ c1 10.0)))
    (test-assert "c+fl real" (approx-equal? 11.0 (real-part sum)))
    (test-assert "c+fl imag" (approx-equal? 2.0 (imag-part sum))))
  ;; Subtraction
  (let ((diff (- c1 c2)))
    (test-assert "c-c real" (approx-equal? -2.0 (real-part diff)))
    (test-assert "c-c imag" (approx-equal? -2.0 (imag-part diff))))
  ;; Multiplication: (1 + 2i) * (3 + 4i) = (3 - 8) + (4 + 6)i = -5 + 10i
  (let ((prod (* c1 c2)))
    (test-assert "c*c real" (approx-equal? -5.0 (real-part prod)))
    (test-assert "c*c imag" (approx-equal? 10.0 (imag-part prod))))
  (let ((prod (* c1 3.0)))
    (test-assert "c*fl real" (approx-equal? 3.0 (real-part prod)))
    (test-assert "c*fl imag" (approx-equal? 6.0 (imag-part prod))))
  ;; Division: (1 + 2i) / (3 + 4i) = ((3 + 8) + (6 - 4)i) / 25 = 11/25 + 2/25 i = 0.44 + 0.08i
  (let ((quot (/ c1 c2)))
    (test-assert "c/c real" (approx-equal? 0.44 (real-part quot)))
    (test-assert "c/c imag" (approx-equal? 0.08 (imag-part quot)))))

;; 5. Formatting (number->string)
(let ((c (make-rectangular 1.5 2.5))
      (c_neg (make-rectangular 1.5 -2.5)))
  (test-equal "number->string complex pos" "1.5+2.5i" (number->string c))
  (test-equal "number->string complex neg" "1.5-2.5i" (number->string c_neg)))

;; 6. Mandelbrot single count test (as in mbrotZ)
(define (test-mbrot-count z0 step z)
  (let* ((max-count 64)
         (radius    4.0)
         (radius^2  (* radius radius)))
    (let ((z0 (+ z0 (* z step))))
      (let loop ((z z0)
                 (c 0))
        (if (= c max-count)
            c
            (let* ((zr (real-part z))
                   (zi (imag-part z))
                   (zr^2 (* zr zr))
                   (zi^2 (* zi zi)))
              (if (> (+ zr^2 zi^2) radius^2)
                  c
                  (loop (+ (* z z) z0) (+ c 1)))))))))

(test-equal "mbrotZ count (0,0)" 5 (test-mbrot-count -1.0-0.5i 0.005 (make-rectangular 0.0 0.0)))

(test-end "complex operations")

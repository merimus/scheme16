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

(test-end "complex operations")

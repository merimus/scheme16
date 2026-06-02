;; R7RS Inexact Operations Compliance Tests
(test-begin "inexact operations")

;; Helper to test floats with tolerance
(define (approx-equal? a b)
  (< (abs (- a b)) 1e-5))

;; 1. Trigonometric functions
(test-assert "sin 0" (approx-equal? 0.0 (sin 0)))
(test-assert "cos 0" (approx-equal? 1.0 (cos 0)))
(test-assert "tan 0" (approx-equal? 0.0 (tan 0)))

;; Test that they accept exact integers and coerce them
(test-assert "sin 0 exact" (approx-equal? 0.0 (sin 0)))
(test-assert "cos 0 exact" (approx-equal? 1.0 (cos 0)))

;; Test asin, acos, atan
(test-assert "asin 0" (approx-equal? 0.0 (asin 0)))
(test-assert "acos 1" (approx-equal? 0.0 (acos 1)))
(test-assert "atan 0" (approx-equal? 0.0 (atan 0)))
(test-assert "atan 1" (approx-equal? 0.785398 (atan 1)))
(test-assert "atan 1 1" (approx-equal? 0.785398 (atan 1 1)))

;; 2. Exponential / Logarithmic
(test-assert "exp 0" (approx-equal? 1.0 (exp 0)))
(test-assert "log e" (approx-equal? 1.0 (log 2.718281828459045)))
(test-assert "log exp" (approx-equal? 42.0 (log (exp 42))))
(test-assert "sqrt 4" (approx-equal? 2.0 (sqrt 4)))
(test-assert "sqrt 2" (approx-equal? 1.41421356 (sqrt 2)))

;; 3. Float state predicates
(test-assert "nan? on NaN" (nan? +nan.0))
(test-assert "nan? on active integer" (not (nan? 42)))
(test-assert "nan? on active float" (not (nan? 3.14)))

(test-assert "infinite? on Inf" (infinite? +inf.0))
(test-assert "infinite? on -Inf" (infinite? -inf.0))
(test-assert "infinite? on active integer" (not (infinite? 42)))
(test-assert "infinite? on active float" (not (infinite? 3.14)))

(test-assert "finite? on active integer" (finite? 42))
(test-assert "finite? on active float" (finite? 3.14))
(test-assert "finite? on Inf" (not (finite? +inf.0)))
(test-assert "finite? on NaN" (not (finite? +nan.0)))

(test-end "inexact operations")

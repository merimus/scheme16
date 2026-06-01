;; R7RS Numerical Operations Compliance Tests
(test-begin "numerical operations")

;; 1. Integer comparisons and sign properties
(test-assert "= same" (= 5 5))
(test-assert "= different" (not (= 5 6)))
(test-assert "< less" (< 3 5))
(test-assert "< not less" (not (< 5 3)))
(test-assert "> greater" (> 10 2))
(test-assert "> not greater" (not (> 2 10)))

(test-assert "zero? zero" (zero? 0))
(test-assert "zero? non-zero" (not (zero? 5)))
(test-assert "positive? pos" (positive? 10))
(test-assert "positive? neg" (not (positive? -5)))
(test-assert "negative? neg" (negative? -10))
(test-assert "negative? pos" (not (negative? 5)))

(test-equal "abs pos" 15 (abs 15))
(test-equal "abs neg" 15 (abs -15))
(test-equal "abs zero" 0 (abs 0))

(test-assert "even? 0" (even? 0))
(test-assert "even? 2" (even? 2))
(test-assert "even? -4" (even? -4))
(test-assert "even? 3" (not (even? 3)))
(test-assert "odd? 1" (odd? 1))
(test-assert "odd? -5" (odd? -5))
(test-assert "odd? 6" (not (odd? 6)))

(test-equal "max basic" 20 (max 10 20))
(test-equal "max with negative" 5 (max -5 5))
(test-equal "min basic" 10 (min 10 20))
(test-equal "min with negative" -5 (min -5 5))

;; 2. Division properties
(test-equal "quotient positive" 3 (quotient 10 3))
(test-equal "quotient negative" -3 (quotient -10 3))
(test-equal "remainder positive" 1 (remainder 10 3))
(test-equal "remainder negative" -1 (remainder -10 3))
(test-equal "modulo same signs" 1 (modulo 10 3))
(test-equal "modulo different signs" 2 (modulo -10 3))
(test-equal "modulo negative divisor" -2 (modulo 10 -3))

;; 3. Flonum operations
(test-assert "flonum? float" (flonum? 3.14))
(test-assert "flonum? int" (not (flonum? 42)))
(test-equal "integer->flonum conversion" 42.0 (integer->flonum 42))

(test-equal "fl+ addition" 4.0 (fl+ 1.5 2.5))
(test-equal "fl- subtraction" 3.5 (fl- 5.5 2.0))
(test-equal "fl* multiplication" 7.0 (fl* 2.0 3.5))
(test-equal "fl/ division" 2.5 (fl/ 10.0 4.0))

(test-assert "fl= equal" (fl= 1.5 1.5))
(test-assert "fl= not equal" (not (fl= 1.5 2.5)))
(test-assert "fl< less" (fl< 1.5 2.5))
(test-assert "fl< not less" (not (fl< 2.5 1.5)))
(test-assert "fl> greater" (fl> 2.5 1.5))
(test-assert "fl> not greater" (not (fl> 1.5 2.5)))
(test-assert "fl<= less or equal" (fl<= 1.5 1.5))
(test-assert "fl<= less or equal 2" (fl<= 1.5 2.5))
(test-assert "fl<= not less or equal" (not (fl<= 2.5 1.5)))
(test-assert "fl>= greater or equal" (fl>= 1.5 1.5))
(test-assert "fl>= greater or equal 2" (fl>= 2.5 1.5))
(test-assert "fl>= not greater or equal" (not (fl>= 1.5 2.5)))

(test-end "numerical operations")

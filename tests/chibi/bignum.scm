;; R7RS Bignum Compliance Tests (SRFI-64)
(test-begin "bignums")

(let ((max-fx 1152921504606846975)
      (min-fx -1152921504606846976))

  ;; 1. Predicates & type hierarchy
  (test-assert "max-fx is fixnum" (not (%bignum? max-fx)))
  (test-assert "max-fx+1 is bignum" (%bignum? (+ max-fx 1)))
  (test-assert "bignum is integer?" (integer? (+ max-fx 1)))
  (test-assert "bignum is exact-integer?" (exact-integer? (+ max-fx 1)))
  (test-assert "bignum is exact?" (exact? (+ max-fx 1)))
  (test-assert "bignum is number?" (number? (+ max-fx 1)))
  (test-assert "positive bignum positive?" (positive? (+ max-fx 10)))
  (test-assert "negative bignum negative?" (negative? (- min-fx 10)))
  (test-assert "bignum not zero?" (not (zero? (+ max-fx 10))))
  (test-assert "even bignum even?" (even? (+ max-fx 1)))
  (test-assert "odd bignum odd?" (odd? (+ max-fx 2)))
  (test-equal "abs negative bignum" (+ max-fx 10) (abs (- 0 (+ max-fx 10))))

  ;; 2. Relational comparisons
  (test-assert "= bignums" (= (+ max-fx 100) (+ max-fx 100)))
  (test-assert "not = bignums" (not (= (+ max-fx 100) (+ max-fx 101))))
  (test-assert "< bignums" (< (+ max-fx 10) (+ max-fx 20)))
  (test-assert "> bignums" (> (+ max-fx 20) (+ max-fx 10)))
  (test-assert "<= bignums" (<= (+ max-fx 10) (+ max-fx 10)))
  (test-assert ">= bignums" (>= (+ max-fx 10) (+ max-fx 10)))
  (test-assert "mixed < fixnum bignum" (< max-fx (+ max-fx 1)))
  (test-assert "mixed > bignum fixnum" (> (+ max-fx 1) max-fx))

  ;; 3. Addition and Subtraction
  (test-equal "+ overflow promotion" 1152921504606846976 (+ max-fx 1))
  (test-equal "- underflow promotion" -1152921504606846977 (- min-fx 1))
  (test-equal "+ normalization to fixnum" max-fx (+ (+ max-fx 10) -10))
  (test-assert "normalized is not bignum" (not (%bignum? (+ (+ max-fx 10) -10))))

  ;; 4. Multiplication
  (test-equal "* promotion" 2305843009213693950 (* max-fx 2))
  (test-equal "* large bignums" 1000000000000000000000000000000 (* 1000000000000000 1000000000000000))
  (test-equal "* by zero normalizes" 0 (* (+ max-fx 100) 0))
  (test-assert "* by 1 identity" (= (+ max-fx 50) (* (+ max-fx 50) 1)))

  ;; 5. Division, Modulo, GCD, LCM
  (test-equal "quotient bignum by fixnum" 1000000000000000 (quotient 1000000000000000000000000000000 1000000000000000))
  (test-equal "remainder bignum" 7 (remainder 1000000000000000000000000000007 10))
  (test-equal "modulo negative bignum" 3 (modulo -1000000000000000000000000000007 10))
  (test-equal "gcd bignums" 500000000000000000000000000000 (gcd 1000000000000000000000000000000 1500000000000000000000000000000))
  (test-equal "lcm bignums" 3000000000000000000000000000000 (lcm 1000000000000000000000000000000 1500000000000000000000000000000))

  ;; 6. Reader, Writer, String Conversions
  (test-equal "number->string base 10" "1152921504606847075" (number->string (+ max-fx 100)))
  (test-equal "number->string base 16" "1000000000000000" (number->string (+ max-fx 1) 16))
  (test-equal "string->number base 10" 123456789012345678901234567890 (string->number "123456789012345678901234567890"))
  (test-equal "string->number base 16" (+ max-fx 1) (string->number "1000000000000000" 16))
  (test-equal "bignum source literal" "1000000000000000000000000" (number->string 1000000000000000000000000))
)

(test-end "bignums")

(import (scheme base)
        (scheme write))

(define (assert-equal expected actual msg)
  (if (equal? expected actual)
      (begin
        (display "PASS: ") (display msg) (newline)
        (flush-output-port))
      (begin
        (display "FAIL: ") (display msg) (newline)
        (display "  Expected: ") (write expected) (newline)
        (display "  Got:      ") (write actual) (newline)
        (flush-output-port)
        (error 'assertion_failed msg))))

(define (test-bignum-predicates)
  (display "--- Starting Bignum Predicates & Number Tower Tests ---") (newline)

  ;; 1. Construct big-pos = 2^60 (0x1000000000000000)
  (let ((big-pos (%bignum-make 1 2)))
    (%bignum-set! big-pos 0 0)
    (%bignum-set! big-pos 1 268435456)

    ;; 2. Construct big-neg = -(2^60 + 1)
    (let ((big-neg (%bignum-make -1 2)))
      (%bignum-set! big-neg 0 1)
      (%bignum-set! big-neg 1 268435456)

      ;; Number Tower Predicates
      (assert-equal #t (integer? 42) "integer? on fixnum")
      (assert-equal #t (integer? big-pos) "integer? on positive bignum")
      (assert-equal #t (integer? big-neg) "integer? on negative bignum")

      (assert-equal #t (exact? big-pos) "exact? on bignum")
      (assert-equal #t (exact-integer? big-pos) "exact-integer? on bignum")
      (assert-equal #t (number? big-pos) "number? on bignum")
      (assert-equal #t (real? big-pos) "real? on bignum")
      (assert-equal #t (rational? big-pos) "rational? on bignum")
      (assert-equal #t (complex? big-pos) "complex? on bignum")

      ;; Sign and parity predicates
      (assert-equal #t (positive? big-pos) "positive? on big-pos")
      (assert-equal #f (negative? big-pos) "negative? on big-pos")
      (assert-equal #f (positive? big-neg) "positive? on big-neg")
      (assert-equal #t (negative? big-neg) "negative? on big-neg")

      (assert-equal #f (zero? big-pos) "zero? on big-pos")
      (assert-equal #f (zero? big-neg) "zero? on big-neg")

      (assert-equal #t (even? big-pos) "even? on big-pos (limb 0 = 0)")
      (assert-equal #f (odd? big-pos) "odd? on big-pos")
      (assert-equal #f (even? big-neg) "even? on big-neg (limb 0 = 1)")
      (assert-equal #t (odd? big-neg) "odd? on big-neg")

      ;; abs
      (let ((abs-neg (abs big-neg)))
        (assert-equal #t (%bignum? abs-neg) "abs of bignum is bignum")
        (assert-equal 1 (%bignum-sign abs-neg) "abs sign is positive")
        (assert-equal 1 (%bignum-ref abs-neg 0) "abs limb 0 matches")
        (assert-equal 268435456 (%bignum-ref abs-neg 1) "abs limb 1 matches"))))

  (display "--- All Bignum Predicate Tests PASSED ---") (newline))

(test-bignum-predicates)

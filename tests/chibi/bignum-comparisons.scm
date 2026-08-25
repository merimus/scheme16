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

(define (test-bignum-comparisons)
  (display "--- Starting Bignum Comparisons Tests ---") (newline)

  ;; Construct b1 = 2^60
  (let ((b1 (%bignum-make 1 2)))
    (%bignum-set! b1 0 0)
    (%bignum-set! b1 1 268435456)

    ;; Construct b2 = 2^60 (identical value)
    (let ((b2 (%bignum-make 1 2)))
      (%bignum-set! b2 0 0)
      (%bignum-set! b2 1 268435456)

      ;; Construct b3 = 2^60 + 1 (larger)
      (let ((b3 (%bignum-make 1 2)))
        (%bignum-set! b3 0 1)
        (%bignum-set! b3 1 268435456)

        ;; Construct bneg = -(2^60)
        (let ((bneg (%bignum-make -1 2)))
          (%bignum-set! bneg 0 0)
          (%bignum-set! bneg 1 268435456)

          ;; 1. Equality (=)
          (assert-equal #t (= b1 b2) "= equal bignums")
          (assert-equal #f (= b1 b3) "= unequal bignums")
          (assert-equal #f (= b1 100) "= bignum and fixnum")
          (assert-equal #f (= 100 b1) "= fixnum and bignum")

          ;; 2. Less than (<)
          (assert-equal #f (< b1 b2) "< equal bignums is false")
          (assert-equal #t (< b1 b3) "< smaller bignum to larger bignum")
          (assert-equal #f (< b3 b1) "< larger bignum to smaller bignum")
          (assert-equal #t (< bneg b1) "< negative bignum to positive bignum")
          (assert-equal #f (< b1 bneg) "< positive bignum to negative bignum")

          (assert-equal #t (< 100 b1) "< fixnum to positive bignum")
          (assert-equal #f (< b1 100) "< positive bignum to fixnum")
          (assert-equal #t (< bneg -100) "< negative bignum to negative fixnum")
          (assert-equal #f (< -100 bneg) "< negative fixnum to negative bignum")

          ;; 3. Greater than (>)
          (assert-equal #f (> b1 b2) "> equal bignums is false")
          (assert-equal #t (> b3 b1) "> larger bignum to smaller bignum")
          (assert-equal #f (> b1 b3) "> smaller bignum to larger bignum")
          (assert-equal #t (> b1 bneg) "> positive bignum to negative bignum")
          (assert-equal #t (> b1 100) "> positive bignum to fixnum")
          (assert-equal #f (> 100 b1) "> fixnum to positive bignum")

          ;; 4. Less-equal (<=) and Greater-equal (>=)
          (assert-equal #t (<= b1 b2) "<= equal bignums")
          (assert-equal #t (<= b1 b3) "<= smaller to larger")
          (assert-equal #f (<= b3 b1) "<= larger to smaller")
          (assert-equal #t (>= b1 b2) ">= equal bignums")
          (assert-equal #t (>= b3 b1) ">= larger to smaller")
          (assert-equal #f (>= b1 b3) ">= smaller to larger"))))))

  (display "--- All Bignum Comparison Tests PASSED ---") (newline))

(test-bignum-comparisons)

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

(define (test-bignum-add-sub)
  (display "--- Starting Bignum Addition & Subtraction Tests ---") (newline)

  ;; Max fixnum is 2^60 - 1 = 1152921504606846975
  ;; Min fixnum is -2^60    = -1152921504606846976
  (let ((max-fx 1152921504606846975)
        (min-fx -1152921504606846976))

    ;; 1. Fixnum overflow on addition
    (let ((b-pos (+ max-fx 1)))
      (assert-equal #t (%bignum? b-pos) "+ max-fx 1 promotes to bignum")
      (assert-equal #t (> b-pos max-fx) "b-pos > max-fx")
      (assert-equal 1 (%bignum-sign b-pos) "b-pos sign is 1")

      ;; 2. Normalization back to fixnum on subtraction
      (let ((back (- b-pos 1)))
        (assert-equal #f (%bignum? back) "- b-pos 1 normalizes back to fixnum")
        (assert-equal max-fx back "value matches max-fx")))

    ;; 3. Fixnum overflow on subtraction
    (let ((b-neg (- min-fx 1)))
      (assert-equal #t (%bignum? b-neg) "- min-fx 1 promotes to bignum")
      (assert-equal #t (< b-neg min-fx) "b-neg < min-fx")
      (assert-equal -1 (%bignum-sign b-neg) "b-neg sign is -1")

      ;; 4. Normalization back to fixnum on addition
      (let ((back (+ b-neg 1)))
        (assert-equal #f (%bignum? back) "+ b-neg 1 normalizes back to fixnum")
        (assert-equal min-fx back "value matches min-fx")))

    ;; 5. Bignum + Bignum and Bignum - Bignum
    (let* ((b1 (+ max-fx 100))
           (b2 (+ max-fx 200))
           (bsum (+ b1 b2))
           (bdiff (- b2 b1)))
      (assert-equal #t (%bignum? bsum) "bsum is bignum")
      (assert-equal #f (%bignum? bdiff) "bdiff (100) normalizes to fixnum")
      (assert-equal 100 bdiff "bdiff is 100")
      (assert-equal #t (= (- bsum b1) b2) "bsum - b1 = b2"))

    ;; 6. Variadic + and - crossing boundaries
    (let ((res (+ max-fx max-fx max-fx 3)))
      (assert-equal #t (%bignum? res) "variadic addition produces bignum")
      (assert-equal 0 (- res max-fx max-fx max-fx 3) "variadic subtraction returns to 0")))

  (display "--- All Bignum Addition & Subtraction Tests PASSED ---") (newline))

(test-bignum-add-sub)

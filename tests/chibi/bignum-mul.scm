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

(define (test-bignum-mul)
  (display "--- Starting Bignum Multiplication Tests ---") (newline)

  (let ((max-fx 1152921504606846975)
        (min-fx -1152921504606846976))

    ;; 1. Fixnum * Fixnum overflow
    (let ((p1 (* max-fx 2)))
      (assert-equal #t (%bignum? p1) "(* max-fx 2) promotes to bignum")
      (assert-equal #t (= p1 (+ max-fx max-fx)) "(* max-fx 2) = (+ max-fx max-fx)"))

    (let ((p2 (* 10000000000 10000000000))) ;; 10^20
      (assert-equal #t (%bignum? p2) "10^10 * 10^10 promotes to bignum")
      (assert-equal 1 (%bignum-sign p2) "10^20 is positive"))

    ;; 2. Multiplication by 0, 1, -1
    (let ((b (+ max-fx 100)))
      (assert-equal 0 (* b 0) "bignum * 0 = 0")
      (assert-equal #f (%bignum? (* b 0)) "bignum * 0 is fixnum")
      (assert-equal #t (= b (* b 1)) "bignum * 1 = bignum")
      (assert-equal -1 (%bignum-sign (* b -1)) "bignum * -1 flips sign")
      (assert-equal #t (= (+ b (* b -1)) 0) "b + (-b) = 0"))

    ;; 3. Bignum * Bignum
    (let* ((b1 (+ max-fx 1)) ;; 2^60
           (b2 (* b1 b1)))   ;; 2^120
      (assert-equal #t (%bignum? b2) "2^60 * 2^60 is bignum")
      (assert-equal 1 (%bignum-sign b2) "2^120 sign is 1")
      (assert-equal #t (> b2 b1) "2^120 > 2^60"))

    ;; 4. Negative * Negative
    (let* ((b1 (- min-fx 1))
           (prod (* b1 -2)))
      (assert-equal 1 (%bignum-sign prod) "negative * negative is positive")
      (assert-equal #t (= prod (* (- 0 b1) 2)) "(-b1) * -2 = b1 * 2")))

  (display "--- All Bignum Multiplication Tests PASSED ---") (newline))

(test-bignum-mul)

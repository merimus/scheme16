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

(define (test-bignum-div)
  (display "--- Starting Bignum Division & GCD/LCM Tests ---") (newline)

  (let ((max-fx 1152921504606846975))

    ;; 1. Quotient
    (let ((p (* max-fx 100)))
      (assert-equal max-fx (quotient p 100) "(quotient (* max-fx 100) 100) = max-fx")
      (assert-equal 100 (quotient p max-fx) "(quotient (* max-fx 100) max-fx) = 100")
      (assert-equal (- 0 max-fx) (quotient (* p -1) 100) "negative quotient"))

    ;; 2. Remainder
    (let ((p (+ (* max-fx 100) 17)))
      (assert-equal 17 (remainder p 100) "remainder of positive bignum")
      (assert-equal -17 (remainder (* p -1) 100) "remainder of negative bignum"))

    ;; 3. Modulo
    (let ((p (+ (* max-fx -100) -17)))
      (assert-equal 83 (modulo p 100) "modulo of negative bignum with positive divisor"))

    ;; 4. GCD and LCM
    (let* ((g (* max-fx 6))
           (a (* max-fx 12))
           (b (* max-fx 18)))
      (assert-equal #t (= g (gcd a b)) "(gcd 12*M 18*M) = 6*M")
      (assert-equal #t (= (* max-fx 36) (lcm a b)) "(lcm 12*M 18*M) = 36*M"))

    ;; 5. Exact rational division / simplification
    (let ((r (/ (* max-fx 12) (* max-fx 18))))
      (assert-equal 2 (numerator r) "numerator of simplified bignum rational is 2")
      (assert-equal 3 (denominator r) "denominator of simplified bignum rational is 3"))

    ;; 6. Multi-limb division with large quotients and remainders
    (let* ((x (expt 10 100))
           (y (expt 10 40))
           (rem 12345678901234567890)
           (dividend (+ (* x y) rem)))
      (assert-equal x (quotient dividend y) "quotient (10^100 * 10^40 + rem) / 10^40 = 10^100")
      (assert-equal rem (remainder dividend y) "remainder (10^100 * 10^40 + rem) % 10^40 = rem")
      (assert-equal y (quotient dividend x) "quotient (10^100 * 10^40 + rem) / 10^100 = 10^40")))

  (display "--- All Bignum Division & GCD/LCM Tests PASSED ---") (newline))

(test-bignum-div)

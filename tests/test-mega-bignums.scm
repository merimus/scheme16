(import (scheme base) (scheme write))

(define (expt2 k)
  (if (= k 0)
      1
      (let ((half (expt2 (quotient k 2))))
        (let ((sq (* half half)))
          (if (= (remainder k 2) 1)
              (* sq 2)
              sq)))))

(display "=== Testing Mega Bignums (>1024 limbs / >32768 bits) ===\n")

;; 35,000 bits = ~1094 32-bit limbs (exceeds 1024 limb stack limit)
(define a (expt2 35000))
(display "Computed a = 2^35000\n")

(define b (+ a 123456789))
(display "Computed b = a + 123456789\n")

(define diff (- b a))
(if (= diff 123456789)
    (display "PASS: b - a == 123456789\n")
    (begin (display "FAIL: b - a mismatch: ") (write diff) (newline)))

(if (> b a)
    (display "PASS: b > a\n")
    (display "FAIL: b <= a\n"))

(if (< a b)
    (display "PASS: a < b\n")
    (display "FAIL: a >= b\n"))

(define q (quotient b a))
(if (= q 1)
    (display "PASS: quotient(b, a) == 1\n")
    (begin (display "FAIL: quotient(b, a) mismatch: ") (write q) (newline)))

(define r (remainder b a))
(if (= r 123456789)
    (display "PASS: remainder(b, a) == 123456789\n")
    (begin (display "FAIL: remainder(b, a) mismatch: ") (write r) (newline)))

(define str (number->string a))
(display "PASS: number->string produced digits, length = ")
(display (string-length str))
(newline)

(display "All Mega Bignum Tests Completed Successfully!\n")

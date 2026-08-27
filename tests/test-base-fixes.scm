(import (scheme base)
        (scheme inexact)
        (scheme complex))

(define failed 0)
(define passed 0)

(define-syntax assert-equal
  (syntax-rules ()
    ((assert-equal expr expected msg)
     (let ((actual expr)
           (exp expected))
       (if (equal? actual exp)
           (begin
             (set! passed (+ passed 1))
             (display "PASS: ")
             (display msg)
             (newline)
             (flush-output-port))
           (begin
             (set! failed (+ failed 1))
             (display "FAIL: ")
             (display msg)
             (display " -- expected ")
             (write exp)
             (display ", got ")
             (write actual)
             (newline)
             (flush-output-port)))))))

(define-syntax assert-true
  (syntax-rules ()
    ((assert-true expr msg)
     (assert-equal expr #t msg))))

(define-syntax assert-false
  (syntax-rules ()
    ((assert-false expr msg)
     (assert-equal expr #f msg))))

;; --- 1. exact & exact? ---
(assert-equal (exact 0.5) (/ 1 2) "exact 0.5 is 1/2")
(assert-equal (exact 0.125) (/ 1 8) "exact 0.125 is 1/8")
(assert-equal (exact 1.5) (/ 3 2) "exact 1.5 is 3/2")
(assert-false (exact? "hello") "exact? on string is #f")
(assert-false (exact? 'sym) "exact? on symbol is #f")
(assert-false (exact? '(1 2)) "exact? on pair is #f")
(assert-true (exact? 42) "exact? on integer is #t")
(assert-true (exact? (/ 1 2)) "exact? on rational is #t")
(assert-false (exact? 42.0) "exact? on flonum is #f")

;; --- 2. eqv? on heap numbers ---
(assert-true (eqv? (/ 1 3) (/ 1 3)) "eqv? on equal rationals is #t")
(assert-true (eqv? (make-rectangular 1 2) (make-rectangular 1 2)) "eqv? on equal complex is #t")
(assert-false (eqv? (/ 1 3) (/ 2 3)) "eqv? on unequal rationals is #f")

;; --- 3. round banker's rounding ---
(assert-equal (round 2.5) 2.0 "round 2.5 is 2.0 (round to even)")
(assert-equal (round 3.5) 4.0 "round 3.5 is 4.0 (round to even)")
(assert-equal (round -0.5) -0.0 "round -0.5 is -0.0 (round to even)")
(assert-equal (round -1.5) -2.0 "round -1.5 is -2.0 (round to even)")
(assert-equal (round 2) 2 "round on exact integer preserves exactness")

;; --- 4. floor, ceiling, truncate on exact rationals ---
(assert-equal (floor (/ 7 3)) 2 "floor 7/3 is 2")
(assert-equal (floor (/ -7 3)) -3 "floor -7/3 is -3")
(assert-equal (ceiling (/ 7 3)) 3 "ceiling 7/3 is 3")
(assert-equal (ceiling (/ -7 3)) -2 "ceiling -7/3 is -2")
(assert-equal (truncate (/ 7 3)) 2 "truncate 7/3 is 2")
;; --- 5. do macro return value ---
(assert-equal (do ((i 0 (+ i 1))) ((= i 10))) #t "do with omitted test expr returns #t")
(assert-equal (do ((i 0 (+ i 1))) ((if (= i 5) 'found #f))) 'found "do with omitted test expr returns test value")
(assert-equal (do ((i 0 (+ i 1))) ((= i 5) 'single-done)) 'single-done "do with 1 test expr returns value")
(assert-equal (do ((i 0 (+ i 1))) ((= i 5) (void) 'multi-done) (void)) 'multi-done "do with 2+ test exprs returns last expr")

;; --- 6. variadic string and char comparisons ---
(assert-true (string=? "abc" "abc" "abc") "string=? 3 args equal")
(assert-false (string=? "abc" "abc" "abd") "string=? 3 args unequal")
(assert-true (string<? "a" "b" "c") "string<? 3 args strictly increasing")
(assert-false (string<? "a" "c" "b") "string<? 3 args not strictly increasing")
(assert-true (string-ci=? "abc" "Abc" "ABC") "string-ci=? 3 args case-insensitive")

(assert-true (char=? #\a #\a #\a) "char=? 3 args equal")
(assert-false (char=? #\a #\a #\b) "char=? 3 args unequal")
(assert-true (char<? #\a #\b #\c) "char<? 3 args strictly increasing")
(assert-false (char<? #\a #\c #\b) "char<? 3 args not strictly increasing")
(assert-true (char-ci=? #\a #\A #\a) "char-ci=? 3 args case-insensitive")

;; --- 7. vector->list and string->list optional arguments ---
(assert-equal (vector->list '#(0 1 2 3 4)) '(0 1 2 3 4) "vector->list full")
(assert-equal (vector->list '#(0 1 2 3 4) 1) '(1 2 3 4) "vector->list with start")
(assert-equal (vector->list '#(0 1 2 3 4) 1 3) '(1 2) "vector->list with start and end")

(assert-equal (string->list "hello") '(#\h #\e #\l #\l #\o) "string->list full")
(assert-equal (string->list "hello" 1) '(#\e #\l #\l #\o) "string->list with start")
(assert-equal (string->list "hello" 1 4) '(#\e #\l #\l) "string->list with start and end")

;; --- 8. bytevector-copy! optional args and overlapping copy ---
(assert-equal (let ((bv (bytevector 1 2 3 4 5)))
                (bytevector-copy! bv 1 bv 0 4)
                (bytevector->list bv))
              '(1 1 2 3 4)
              "bytevector-copy! shift right overlapping")
(assert-equal (let ((bv (bytevector 1 2 3 4 5)))
                (bytevector-copy! bv 0 bv 1 5)
                (bytevector->list bv))
              '(2 3 4 5 5)
              "bytevector-copy! shift left overlapping")

;; --- 9. gcd & append optimizations ---
(assert-equal (gcd 0 0) 0 "gcd 0 0 is 0")
(assert-equal (gcd 12 18) 6 "gcd 12 18 is 6")
(assert-equal (gcd -12 18) 6 "gcd -12 18 is 6")
(assert-equal (gcd 1024 256) 256 "gcd powers of 2")
(assert-equal (gcd 35 49 14) 7 "gcd variadic")
(assert-equal (append '(1 2) '(3 4) '(5 6)) '(1 2 3 4 5 6) "append variadic")
;; --- 10. numeric predicates on complex numbers and unary negation ---
(assert-true (real? 42) "real? on integer is #t")
(assert-true (real? 42.0) "real? on flonum is #t")
(assert-true (real? (/ 1 2)) "real? on rational is #t")
(assert-true (real? (make-rectangular 5 0)) "real? on complex with zero imag is #t")
(assert-true (real? (make-rectangular 5.5 0.0)) "real? on complex with 0.0 imag is #t")
(assert-false (real? (make-rectangular 5 2)) "real? on complex with non-zero imag is #f")
(assert-true (rational? 42) "rational? on integer is #t")
(assert-true (rational? (/ 3 4)) "rational? on rational is #t")
(assert-true (rational? (make-rectangular 5 0)) "rational? on complex with zero imag and integer real is #t")
(assert-false (rational? (make-rectangular 5 2)) "rational? on complex with non-zero imag is #f")
(assert-equal (- 5.0) -5.0 "unary - on flonum")
(assert-equal (exact (round 0.0)) 0 "exact round 0.0 is 0")
(assert-equal (exact (round 255.0)) 255 "exact round 255.0 is 255")
(assert-equal (number->string (make-rectangular 1.5 2.5)) "1.5+2.5i" "number->string on complex")
(assert-equal (number->string (make-rectangular 1.5 -2.5)) "1.5-2.5i" "number->string on complex negative imag")
(assert-equal (real-part (* (make-rectangular 1.0 2.0) (make-rectangular 3.0 4.0))) -5.0 "complex * real part")
(assert-equal (imag-part (* (make-rectangular 1.0 2.0) (make-rectangular 3.0 4.0))) 10.0 "complex * imag part")

(newline)
(display "Summary: ")
(display passed)
(display " passed, ")
(display failed)
(display " failed.")
(newline)

(if (> failed 0)
    (error "test-base-fixes failed" failed)
    #t)

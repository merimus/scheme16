(import (scheme base) (scheme write) (scheme process-context))

(define (assert-equal name actual expected)
  (if (equal? actual expected)
      (begin
        (display "PASS: ")
        (display name)
        (newline))
      (begin
        (display "FAIL: ")
        (display name)
        (display " - Expected: ")
        (display expected)
        (display ", Got: ")
        (display actual)
        (newline)
        (exit 1))))

(display "=== Running Flonum Unboxing Unit Tests ===\n")

;; 1. Simple flonum arithmetic
(assert-equal "fl+ basic" (fl+ 1.5 2.5) 4.0)
(assert-equal "fl- basic" (fl- 5.5 2.0) 3.5)
(assert-equal "fl* basic" (fl* 2.0 3.5) 7.0)
(assert-equal "fl/ basic" (fl/ 10.0 4.0) 2.5)

;; 2. Deeply nested flonum arithmetic (testing intermediate unboxed stack & register passing)
(assert-equal "nested flonum arithmetic 1"
              (fl+ (fl* 2.0 3.0) (fl- 10.0 4.0))
              12.0)

(assert-equal "nested flonum arithmetic 2"
              (fl+ (fl* (fl+ 1.5 0.5) (fl- 5.0 2.0))
                   (fl/ 12.0 (fl+ 1.0 2.0)))
              10.0)

;; 3. Flonum conversions & comparisons
(assert-equal "integer->flonum" (integer->flonum 42) 42.0)
(assert-equal "fl= true" (fl= (fl+ 1.0 1.0) 2.0) #t)
(assert-equal "fl< true" (fl< (fl* 2.0 2.0) 5.0) #t)
(assert-equal "fl> false" (fl> (fl/ 10.0 2.0) 6.0) #f)
(assert-equal "fl<= true" (fl<= (fl+ 2.0 3.0) 5.0) #t)
(assert-equal "fl>= true" (fl>= (fl- 10.0 4.0) 6.0) #t)

;; 4. Flonum loop recursion
(define (fl-sum n acc)
  (if (fl= n 0.0)
      acc
      (fl-sum (fl- n 1.0) (fl+ acc n))))

(assert-equal "flonum loop recursion" (fl-sum 100.0 0.0) 5050.0)

(display "ALL FLONUM UNBOXING TESTS PASSED SUCCESSFULLY!\n")

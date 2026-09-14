(import (scheme base)
        (scheme write))

(define (assert-equal expected actual msg)
  (unless (equal? expected actual)
    (display "ASSERTION FAILED: ")
    (display msg)
    (display " | Expected: ")
    (write expected)
    (display " | Got: ")
    (write actual)
    (newline)
    (sys-exit 1)))

;; 1. Flonum arithmetic as first-class procedures
(let ((f fl+))
  (assert-equal 4.0 (f 1.5 2.5) "fl+ as first-class procedure"))

(let ((f fl-))
  (assert-equal 3.0 (f 5.0 2.0) "fl- as first-class procedure"))

(let ((f fl*))
  (assert-equal 12.0 (f 3.0 4.0) "fl* as first-class procedure"))

(let ((f fl/))
  (assert-equal 5.0 (f 10.0 2.0) "fl/ as first-class procedure"))

(let ((f fl=))
  (assert-equal #t (f 2.0 2.0) "fl= as first-class procedure"))

;; 2. Integer division and remainder as first-class procedures
(let ((f quotient))
  (assert-equal 3 (f 20 6) "quotient as first-class procedure"))

(let ((f remainder))
  (assert-equal 2 (f 20 6) "remainder as first-class procedure"))

(let ((f modulo))
  (assert-equal 4 (f -20 6) "modulo as first-class procedure"))

;; 3. Heap tag inspection
(let ((f %heap-tag))
  (assert-equal 0 (f (cons 1 2)) "%heap-tag for pair"))

;; 4. Object allocation
(let ((f allocate-raw-nursery-object))
  (let ((vec (f 4 5)))
    (assert-equal 5 (vector-length vec) "allocate-raw-nursery-object for vector")))

;; 5. Nullary primitives
(let ((f trigger-stackmap-dump))
  (f))

(let ((f sys-thread-yield!))
  (f))

;; 6. Higher-order map with primitives
(let ((res (map fl+ '(1.0 2.0 3.0) '(4.0 5.0 6.0))))
  (assert-equal '(5.0 7.0 9.0) res "map fl+ over lists"))

(let ((res (map quotient '(10 20 30) '(2 3 4))))
  (assert-equal '(5 6 7) res "map quotient over lists"))

(display "All first-class primitive tests PASSED!\n")

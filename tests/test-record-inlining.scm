(import (scheme base)
        (scheme write))

(define (assert-true cond msg)
  (if cond
      (begin (display "PASS: ") (display msg) (newline))
      (begin (display "FAIL: ") (display msg) (newline) (error "Test failed" msg))))

(define-record-type point
  (make-point x y z)
  point?
  (x point-x set-point-x!)
  (y point-y set-point-y!)
  (z point-z set-point-z!))

(let ((pt (make-point 10 20 30)))
  (assert-true (point? pt) "point? predicate")
  (assert-true (= (point-x pt) 10) "point-x getter")
  (assert-true (= (point-y pt) 20) "point-y getter")
  (assert-true (= (point-z pt) 30) "point-z getter")
  (set-point-x! pt 100)
  (set-point-y! pt 200)
  (set-point-z! pt 300)
  (assert-true (= (point-x pt) 100) "point-x updated")
  (assert-true (= (point-y pt) 200) "point-y updated")
  (assert-true (= (point-z pt) 300) "point-z updated"))

(display "All record inlining unit tests PASSED!\n")

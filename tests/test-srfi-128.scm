(import (scheme base)
        (scheme write)
        (srfi 128))

(define (main)
  ;; 1. Eq comparator test
  (let ((eq-cmp (make-eq-comparator)))
    (if (and (comparator? eq-cmp)
             (=? eq-cmp 'a 'a)
             (not (=? eq-cmp 'a 'b)))
        (write-string "PASS: srfi-128 eq comparator\n")
        (error "FAIL: srfi-128 eq comparator")))

  ;; 2. Default comparator ordering and equality test
  (let ((def-cmp (make-default-comparator)))
    (if (and (=? def-cmp 10 10)
             (<? def-cmp 5 10)
             (>? def-cmp 20 10)
             (=? def-cmp "hello" "hello")
             (<? def-cmp "abc" "def"))
        (write-string "PASS: srfi-128 default comparator ordering\n")
        (error "FAIL: srfi-128 default comparator ordering")))

  ;; 3. Custom comparator creation
  (let ((int-cmp (make-comparator integer? = < number-hash)))
    (if (and (comparator? int-cmp)
             (=? int-cmp 42 42)
             (<? int-cmp 10 20))
        (write-string "PASS: srfi-128 custom comparator\n")
        (error "FAIL: srfi-128 custom comparator"))))

(main)

(test-begin "records")

(define-record-type <point>
  (make-point x y)
  point?
  (x point-x point-x-set!)
  (y point-y))

(define p (make-point 10 20))

(test-assert (point? p))
(test-assert (not (point? '(record <point> (x . 10) (y . 20))))) ; Predicate checks tag structure correctly
(test-equal 10 (point-x p))
(test-equal 20 (point-y p))

(point-x-set! p 99)
(test-equal 99 (point-x p))

;; Nested / multiple records
(define-record-type <person>
  (make-person name age)
  person?
  (name person-name)
  (age person-age person-age-set!))

(define alice (make-person "Alice" 30))
(test-assert (person? alice))
(test-assert (not (point? alice)))
(test-equal "Alice" (person-name alice))
(test-equal 30 (person-age alice))

(person-age-set! alice 31)
(test-equal 31 (person-age alice))

(test-end)

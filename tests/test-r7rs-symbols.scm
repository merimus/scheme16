(import (scheme base)
        (scheme char))

(display "Testing exact-integer?...\n")
(unless (exact-integer? 42) (error "exact-integer? failed for 42"))
(unless (not (exact-integer? 3.14)) (error "exact-integer? failed for 3.14"))

(display "Testing truncate...\n")
(unless (= (truncate 3.7) 3.0) (error "truncate failed for 3.7"))
(unless (= (truncate -3.7) -3.0) (error "truncate failed for -3.7"))
(unless (= (truncate 5) 5) (error "truncate failed for 5"))

(display "Testing exact-integer-sqrt...\n")
(let-values (((s r) (exact-integer-sqrt 10)))
  (unless (and (= s 3) (= r 1)) (error "exact-integer-sqrt failed for 10")))

(display "Testing string-ci=?...\n")
(unless (string-ci=? "Hello" "hello") (error "string-ci=? failed"))

(display "Testing utf8->string...\n")
(let ((bv (make-bytevector 3)))
  (bytevector-u8-set! bv 0 97)
  (bytevector-u8-set! bv 1 98)
  (bytevector-u8-set! bv 2 99)
  (unless (string=? (utf8->string bv) "abc") (error "utf8->string failed")))

(display "Testing apply...\n")
(unless (= (apply + '(1 2 3 4)) 10) (error "apply failed for list"))
(unless (= (apply + 1 2 '(3 4)) 10) (error "apply failed for varargs"))
(unless (equal? (apply append '((1 2) (3 4))) '(1 2 3 4)) (error "apply append failed"))

(display "Testing multi-list map and for-each...\n")
(let ((sum 0))
  (for-each (lambda (x y) (set! sum (+ sum x y))) '(1 2 3) '(10 20 30))
  (unless (= sum 66) (error "multi-list for-each failed")))

(display "Testing variadic max and min...\n")
(unless (= (max 5) 5) (error "1-arg max failed"))
(unless (= (max 2 8 4 1) 8) (error "multi-arg max failed"))
(unless (= (min 5) 5) (error "1-arg min failed"))
(unless (= (min 2 8 -4 1) -4) (error "multi-arg min failed"))

(display "Testing member and assoc with optional compare...\n")
(unless (member "B" '("A" "b" "C") string-ci=?) (error "member with compare failed"))
(unless (not (member "B" '("A" "b" "C"))) (error "member without compare failed"))
(unless (equal? (assoc "B" '(("A" 1) ("b" 2) ("C" 3)) string-ci=?) '("b" 2)) (error "assoc with compare failed"))

(display "Testing vector-copy and string-copy with bounds...\n")
(let ((v #(1 2 3 4 5)))
  (unless (equal? (vector-copy v) #(1 2 3 4 5)) (error "vector-copy 1-arg failed"))
  (unless (equal? (vector-copy v 2) #(3 4 5)) (error "vector-copy 2-arg failed"))
  (unless (equal? (vector-copy v 1 4) #(2 3 4)) (error "vector-copy 3-arg failed")))
(let ((s "hello"))
  (unless (string=? (string-copy s) "hello") (error "string-copy 1-arg failed"))
  (unless (string=? (string-copy s 2) "llo") (error "string-copy 2-arg failed"))
  (unless (string=? (string-copy s 1 4) "ell") (error "string-copy 3-arg failed")))

(display "Testing vector-fill! with bounds...\n")
(let ((v (vector 1 2 3 4 5)))
  (vector-fill! v 9 1 4)
  (unless (equal? v #(1 9 9 9 5)) (error "vector-fill! with bounds failed")))

(display "Testing vector-map and vector-for-each with shortest vector...\n")
(let ((v1 #(1 2 3))
      (v2 #(10 20 30 40)))
  (unless (equal? (vector-map + v1 v2) #(11 22 33)) (error "vector-map with shortest vector failed")))

(display "All R7RS library symbol unit tests PASSED!\n")

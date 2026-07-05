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

(display "All R7RS library symbol unit tests PASSED!\n")

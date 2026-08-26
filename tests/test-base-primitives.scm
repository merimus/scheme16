(import (scheme base) (scheme write))

(define (assert-equal label expected actual)
  (if (equal? expected actual)
      (begin (display "PASS: ") (display label) (newline))
      (begin
        (display "FAIL: ") (display label)
        (display " (expected ") (write expected)
        (display ", got ") (write actual)
        (display ")") (newline)
        (error "assertion failure"))))

;; 1. list->string and make-string
(assert-equal "list->string empty" "" (list->string '()))
(assert-equal "list->string 4 chars" "abcd" (list->string '(#\a #\b #\c #\d)))
(assert-equal "make-string 0" "" (make-string 0))
(assert-equal "make-string 5 z" "zzzzz" (make-string 5 #\z))
(assert-equal "make-string 3 space" "   " (make-string 3))

;; 2. append
(assert-equal "append null" '() (append))
(assert-equal "append single" '(1 2 3) (append '(1 2 3)))
(assert-equal "append two" '(1 2 3 4) (append '(1 2) '(3 4)))
(assert-equal "append three" '(1 2 3 4 5 6) (append '(1 2) '(3 4) '(5 6)))
(assert-equal "append improper" '(1 2 . 3) (append '(1 2) 3))

;; 3. string-compare and string=?
(assert-equal "string=? equal" #t (string=? "hello" "hello"))
(assert-equal "string=? unequal" #f (string=? "hello" "world"))
(assert-equal "string<?" #t (string<? "abc" "abd"))
(assert-equal "string<=? equal" #t (string<=? "abc" "abc"))
(assert-equal "string>?" #t (string>? "xyz" "abc"))
(assert-equal "string>=? equal" #t (string>=? "xyz" "xyz"))

;; 4. expt
(assert-equal "expt zero power" 1 (expt 2 0))
(assert-equal "expt 2 10" 1024 (expt 2 10))
(assert-equal "expt 3 4" 81 (expt 3 4))
(assert-equal "expt 2 16" 65536 (expt 2 16))

;; 5. list? (including cycle detection)
(assert-equal "list? null" #t (list? '()))
(assert-equal "list? proper" #t (list? '(1 2 3)))
(assert-equal "list? pair" #f (list? '(1 . 2)))
(assert-equal "list? number" #f (list? 42))
(let ((cyclic-lst (list 1 2)))
  (set-cdr! (cdr cyclic-lst) cyclic-lst)
  (assert-equal "list? cyclic" #f (list? cyclic-lst)))

;; 6. exact-integer-sqrt and integer-length
(assert-equal "integer-length 0" 0 (integer-length 0))
(assert-equal "integer-length 1" 1 (integer-length 1))
(assert-equal "integer-length 2" 2 (integer-length 2))
(assert-equal "integer-length 7" 3 (integer-length 7))
(assert-equal "integer-length 8" 4 (integer-length 8))
(assert-equal "integer-length -8" 4 (integer-length -8))
(assert-equal "integer-length (expt 2 60)" 61 (integer-length (expt 2 60)))
(assert-equal "integer-length (expt 2 500)" 501 (integer-length (expt 2 500)))

(call-with-values (lambda () (exact-integer-sqrt 0))
  (lambda (s r)
    (assert-equal "sqrt 0" '(0 . 0) (cons s r))))
(call-with-values (lambda () (exact-integer-sqrt 10))
  (lambda (s r)
    (assert-equal "sqrt 10" '(3 . 1) (cons s r))))
(call-with-values (lambda () (exact-integer-sqrt 100))
  (lambda (s r)
    (assert-equal "sqrt 100" '(10 . 0) (cons s r))))
(call-with-values (lambda () (exact-integer-sqrt 1000000))
  (lambda (s r)
    (assert-equal "sqrt 1000000" '(1000 . 0) (cons s r))))
(let* ((base (expt 10 100))
       (val (+ (* base base) 12345)))
  (call-with-values (lambda () (exact-integer-sqrt val))
    (lambda (s r)
      (assert-equal "sqrt (10^100)^2 + 12345: s" base s)
      (assert-equal "sqrt (10^100)^2 + 12345: r" 12345 r))))

;; 7. apply (0 to 16 arguments)
(assert-equal "apply 10 args" 55 (apply + '(1 2 3 4 5 6 7 8 9 10)))
(assert-equal "apply 16 args" #(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)
              (apply vector 1 2 3 4 '(5 6 7 8 9 10 11 12 13 14 15 16)))

;; 8. vector-map and vector-for-each
(assert-equal "vector-map 1-vec" #(2 3 4) (vector-map (lambda (x) (+ x 1)) #(1 2 3)))
(assert-equal "vector-map 2-vec" #(11 22 33) (vector-map + #(1 2 3) #(10 20 30)))
(assert-equal "vector-map 3-vec" #(111 222 333) (vector-map + #(1 2 3) #(10 20 30) #(100 200 300)))

;; 9. map and for-each multi-list
(assert-equal "map 2-list" '(11 22 33) (map + '(1 2 3) '(10 20 30)))
(assert-equal "map 3-list" '(111 222 333) (map + '(1 2 3) '(10 20 30) '(100 200 300)))

;; 10. gcd and lcm
(assert-equal "gcd 0-args" 0 (gcd))
(assert-equal "gcd 1-arg" 12 (gcd 12))
(assert-equal "gcd 2-args" 6 (gcd 12 18))
(assert-equal "gcd 3-args" 6 (gcd 12 18 24))
(assert-equal "lcm 0-args" 1 (lcm))
(assert-equal "lcm 1-arg" 12 (lcm 12))
(assert-equal "lcm 2-args" 12 (lcm 4 6))
(assert-equal "lcm 3-args" 24 (lcm 4 6 8))

(display "ALL BASE PRIMITIVE UNIT TESTS PASSED!\n")

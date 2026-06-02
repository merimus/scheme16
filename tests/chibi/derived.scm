;; 4.2 Derived expression types compliance tests
(test-begin "4.2 Derived expression types")

(test-equal "cond simple test" 'greater
    (cond ((> 3 2) 'greater)
          ((< 3 2) 'less)))

(test-equal "cond else test" 'equal
    (cond ((> 3 3) 'greater)
          ((< 3 3) 'less)
          (else 'equal)))

(test-equal "cond => recipient" 2
    (cond ((assv 'b '((a 1) (b 2))) => cadr)
          (else #f)))

(test-equal "case simple test" 'composite
    (case (* 2 3)
      ((2 3 5 7) 'prime)
      ((1 4 6 8 9) 'composite)
      (else 'other)))

(let ((val (car '(c d))))
  (test-equal "case equivalent test" 'c
      (case val
        ((a e i o u) 'vowel)
        ((w y) 'semivowel)
        (else val))))

(test-equal "and true" #t (and (= 2 2) (> 2 1)))
(test-equal "and false" #f (and (= 2 2) (< 2 1)))
(test-equal "and last value" '(f g) (and 1 2 'c '(f g)))
(test-equal "and empty" #t (and))

(test-equal "or first true" #t (or (= 2 2) (> 2 1)))
(test-equal "or second true" #t (or (= 2 2) (< 2 1)))
(test-equal "or all false" #f (or #f #f #f))
(test-equal "or short-circuit" '(b c) (or (memq 'b '(a b c)) (error 'srfi-64 "should not evaluate second branch")))

(test-equal "let simple" 6 (let ((x 2) (y 3)) (* x y)))

(test-equal "let nested" 35 (let ((x 2) (y 3))
  (let ((x 7)
        (z (+ x y)))
    (* z x))))

(test-equal "let* nested" 70 (let ((x 2) (y 3))
  (let* ((x 7)
         (z (+ x y)))
    (* z x))))

(test-equal "letrec mutual recursion" #t
    (letrec ((even?
              (lambda (n)
                (if (zero? n)
                    #t
                    (odd? (- n 1)))))
             (odd?
              (lambda (n)
                (if (zero? n)
                    #f
                    (even? (- n 1))))))
      (even? 88)))

(test-equal "quasiquote list simple" '(list 3 4) `(list ,(+ 1 2) 4))
(let ((name 'a))
  (test-equal "quasiquote unquote symbol" '(list a (quote a)) `(list ,name ',name)))
(test-equal "quasiquote unquote-splicing" '(a 3 4 5 6 b) `(a ,(+ 1 2) ,@(map abs '(4 -5 6)) b))

(let ((square (lambda (x) (* x x))))
  (test-equal "quasiquote vector" #(10 5 4 16 9 8) `#(10 5 ,(square 2) ,@(map square '(4 3)) 8)))

(let ((foo (lambda (x y) (list 'foo x y))))
  (test-equal "quasiquote nested 1" '(a `(b ,(+ 1 2) ,(foo 4 d) e) f)
      `(a `(b ,(+ 1 2) ,(foo ,(+ 1 3) d) e) f)))

(let ((name1 'x)
      (name2 'y))
   (test-equal "quasiquote nested 2" '(a `(b ,x ,'y d) e) `(a `(b ,,name1 ,',name2 d) e)))

(test-equal "quasiquote explicit 1" '(list 3 4) (quasiquote (list (unquote (+ 1 2)) 4)))
(test-equal "quasiquote explicit 2" `(list ,(+ 1 2) 4) (quasiquote (list (unquote (+ 1 2)) 4)))

(test-equal "letrec* arithmetic sequential check" 6
    (letrec* ((a 1)
              (b (+ a 2))
              (c (+ b 3)))
      c))

(test-equal "letrec* mutual recursion and sequential evaluation" 5
    (letrec* ((p
               (lambda (x)
                 (+ 1 (q (- x 1)))))
              (q
               (lambda (y)
                 (if (zero? y)
                     0
                     (+ 1 (p (- y 1))))))
              (x (p 5))
              (y x))
             y))

(test-end "4.2 Derived expression types")

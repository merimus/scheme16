;; 4.2 Derived expression types compliance tests
(test-begin "4.2 Derived expression types")

(test-equal "cond simple test" 'greater
    (cond ((> 3 2) 'greater)
          ((< 3 2) 'less)))

(test-equal "cond else test" 'equal
    (cond ((> 3 3) 'greater)
          ((< 3 3) 'less)
          (else 'equal)))

(let ((entry (assv 'b '((a 1) (b 2)))))
  (test-equal "cond equivalent test" 2 (if entry (cadr entry) #f)))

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

(test-end "4.2 Derived expression types")

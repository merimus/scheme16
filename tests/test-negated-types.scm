(import (scheme base)
        (scheme write)
        (scheme cxr)
        (simplify)
        (type-inference))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

;; Test: (If (If (IntegerP (Var x)) (Bool #f) (Bool #t))
;;           (Var alternate)
;;           (App (Var +) ((Var x) (Int 1))))
;;
;; This should simplify to:
;; (If (IntegerP (Var x))
;;     (Plus (Var x) (Int 1))
;;     (Var alternate))
;;
;; Note that (Var +) must be specialized to Plus in the branch where x is known to be a fixnum.

(let* ((input '(If (If (IntegerP (Var x)) (Bool #f) (Bool #t))
                   (Var alternate)
                   (App (Var +) ((Var x) (Int 1)))))
       (res (simplify-ast input)))
  (test-equal? "Nested If negation unwrapped" 'If (car res))
  (test-equal? "Test is nested test" '(IntegerP (Var x)) (cadr res))
  (test-equal? "Consequent specialized to Plus due to type propagation" '(Plus (Var x) (Int 1)) (caddr res))
  (test-equal? "Alternate remains alternate" '(Var alternate) (cadddr res)))

(display "All negated type tests passed successfully!\n")

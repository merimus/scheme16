(import (scheme base)
        (scheme write)
        (scheme cxr)
        (anf))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

;; Helper to verify if an expression is an atom
(define (is-atom? x)
  (and (pair? x) (memq (car x) '(Int Flonum Bool LitStr LitSym Var Null Void))))

;; 1. Atomic leaves
(test-equal? "Atom Fixnum" '(Int 42) (ast->anf '(Int 42)))
(test-equal? "Atom Var" '(Var x) (ast->anf '(Var x)))
(test-equal? "Atom Null" '(Null) (ast->anf '(Null)))

;; 2. Simple addition (already atomic)
(test-equal? "Simple Addition"
             '(%bin+ (Int 1) (Int 2))
             (ast->anf '(%bin+ (Int 1) (Int 2))))

;; 3. Nested expression normalization: (+ (* 1 2) 3) -> (Let ((t1 (* 1 2))) (+ t1 3))
(let ((res (ast->anf '(%bin+ (%bin* (Int 1) (Int 2)) (Int 3)))))
  (test-equal? "Nested addition tag" 'Let (car res))
  (let ((bindings (cadr res))
        (body (caddr res)))
    (test-equal? "Number of bindings" 1 (length bindings))
    (let ((b1 (car bindings)))
      (test-equal? "Binding value" '(%bin* (Int 1) (Int 2)) (cadr b1))
      (let ((tmp-var (car b1)))
        (test-equal? "Body is addition with tmp var"
                     `(%bin+ (Var ,tmp-var) (Int 3))
                     body)))))

;; 4. Nested Conditional test normalization: (if (if x y z) 1 2)
;; Should normalize the test (if x y z) into a temporary
(let ((res (ast->anf '(If (If (Var x) (Var y) (Var z)) (Int 1) (Int 2)))))
  (test-equal? "Nested conditional test tag" 'Let (car res))
  (let ((bindings (cadr res))
        (body (caddr res)))
    (test-equal? "Nested conditional test body is If" 'If (car body))
    (test-equal? "Nested conditional test body test is Var" `(Var ,(caar bindings)) (cadr body))))

;; 5. Application of nested expression
;; (App (Var f) ((%bin+ (Int 1) (Int 2))))
(let ((res (ast->anf '(App (Var f) ((%bin+ (Int 1) (Int 2)))))))
  (test-equal? "App nested argument Let tag" 'Let (car res))
  (let ((bindings (cadr res))
        (body (caddr res)))
    (test-equal? "App nested argument body is App" 'App (car body))
    (test-equal? "App body operator" '(Var f) (cadr body))
    (test-equal? "App body args" `((Var ,(caar bindings))) (caddr body))))

;; 6. Let binding normalization: (Let ((x (+ 1 2))) (* x 3))
;; Since (+ 1 2) is already in ANF, it should remain in the let binding
(test-equal? "Let binding already ANF"
             '(Let ((x (%bin+ (Int 1) (Int 2)))) (%bin* (Var x) (Int 3)))
             (ast->anf '(Let ((x (%bin+ (Int 1) (Int 2)))) (%bin* (Var x) (Int 3)))))

;; 7. Let binding with nested expression: (Let ((x (+ (* 1 2) 3))) (* x 4))
;; Should normalize the bound value (+ (* 1 2) 3) to: (Let ((t1 (* 1 2))) (+ t1 3))
(let ((res (ast->anf '(Let ((x (%bin+ (%bin* (Int 1) (Int 2)) (Int 3)))) (%bin* (Var x) (Int 4))))))
  (test-equal? "Let nested value tag" 'Let (car res))
  (let ((bindings (cadr res))
        (body (caddr res)))
    (test-equal? "Let nested value inner tag is Let" 'Let (car (cadr (car bindings))))
    (test-equal? "Let nested value body" '%bin* (car body))))

(display "All ANF unit tests passed successfully!\n")

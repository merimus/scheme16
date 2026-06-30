(import (scheme base)
        (scheme write)
        (scheme cxr)
        (desugar))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

;; 1. Add1 / Sub1 desugaring
(test-equal? "Add1 simple" '(Plus (Var x) (Int 1)) (desugar-ast '(Add1 (Var x))))
(test-equal? "Sub1 simple" '(Minus (Var x) (Int 1)) (desugar-ast '(Sub1 (Var x))))

;; 2. Begin desugaring
(test-equal? "Begin single expression" '(Var x) (desugar-ast '(Begin ((Var x)))))

(let* ((input '(Begin ((Var x) (Var y))))
       (res (desugar-ast input)))
  (test-equal? "Begin multi-expression Let tag" 'Let (car res))
  (let ((bindings (cadr res))
        (body (caddr res)))
    (test-equal? "One binding in Begin-Let" 1 (length bindings))
    (test-equal? "Binding value is first expression" '(Var x) (cadr (car bindings)))
    (test-equal? "Body is second expression" '(Var y) body)))

;; 3. Global Primitive Eta-Expansion
(let* ((input '(Var cons))
       (res (desugar-ast input)))
  (test-equal? "Standalone global 'cons' gets eta-expanded to Lambda" 'Lambda (car res))
  (let ((args (cadr res))
        (body (caddr res)))
    (test-equal? "Arity of 'cons' is 2" 2 (length args))
    (test-equal? "Body is Cons node" 'Cons (car body))
    (test-equal? "Cons arguments are Var references to lambda parameters"
                (map (lambda (a) (list 'Var a)) args)
                (cdr body))))

;; 4. Shadowed Primitive (No Eta-Expansion)
(let* ((input '(Let ((cons (Int 42))) (Var cons)))
       (res (desugar-ast input)))
  (test-equal? "Shadowed 'cons' remains Var under Let"
               '(Let ((cons (Int 42))) (Var cons))
               res))

;; 5. Nested / Combined desugaring
(let* ((input '(Let ((x (Add1 (Var a))))
                 (Begin ((App (Var +) ((Var x) (Sub1 (Var x))))
                         (Var x)))))
       (res (desugar-ast input)))
  (test-equal? "Let binding value is Plus" '(Plus (Var a) (Int 1)) (cadr (car (cadr res))))
  (let* ((body (caddr res))
         (first-in-begin (cadr (car (cadr body)))))
    (test-equal? "Sub1 inside App is Minus" '(Minus (Var x) (Int 1)) (cadr (caddr first-in-begin)))))

(display "All desugar unit tests passed successfully!\n")

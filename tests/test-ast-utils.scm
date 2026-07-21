(import (scheme base)
        (scheme write)
        (scheme16 ast-utils))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

(test-equal? "ast-atom? Int" #t (ast-atom? '(Int 42)))
(test-equal? "ast-atom? Var" #t (ast-atom? '(Var x)))
(test-equal? "ast-atom? Plus" #f (ast-atom? '(Plus (Int 1) (Int 2))))

(test-equal? "remove-duplicates empty" '() (remove-duplicates '()))
(test-equal? "remove-duplicates unique" '(a b c) (remove-duplicates '(a b c)))
(test-equal? "remove-duplicates with dups" '(a b c) (remove-duplicates '(a b a c b)))
(test-equal? "lambda-free-vars Lambda" '(a b) (lambda-free-vars '(Lambda (x) (Plus (Var x) (Int 1)) (a b) 6 #t)))
(test-equal? "lambda-free-vars LambdaRest" '(c d) (lambda-free-vars '(LambdaRest (x) y (Plus (Var x) (Int 1)) (c d) 6 #t)))
(display "All ast-utils unit tests passed successfully!\n")

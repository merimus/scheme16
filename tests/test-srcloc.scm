(import (scheme base)
        (scheme write)
        (scheme cxr)
        (scheme16 ast-utils)
        (parse)
        (closure)
        (analysis)
        (anf)
        (simplify))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

;; 1. AST utility accessor tests
(let ((node (make-ast-lambda '(x) '(Plus (Var x) (Int 1)) '() 0 #t "my_func (test.scm:10)")))
  (test-equal? "ast-lambda-debug-name accessor" "my_func (test.scm:10)" (ast-lambda-debug-name node))
  (let ((rebuilt (ast-lambda-with-body node '(Plus (Var x) (Int 2)))))
    (test-equal? "ast-lambda-with-body preserves debug-name" "my_func (test.scm:10)" (ast-lambda-debug-name rebuilt))))

(let ((node (make-ast-lambda-rest '(x) 'y '(Plus (Var x) (Int 1)) '() 0 #t "my_rest_func (test.scm:20)")))
  (test-equal? "ast-lambda-rest-debug-name accessor" "my_rest_func (test.scm:20)" (ast-lambda-rest-debug-name node))
  (let ((rebuilt (ast-lambda-rest-with-body node '(Plus (Var x) (Int 2)))))
    (test-equal? "ast-lambda-rest-with-body preserves debug-name" "my_rest_func (test.scm:20)" (ast-lambda-rest-debug-name rebuilt))))

;; 2. Parser location propagation tests
(let ((parsed (parse (list 'lambda '(x) '(+ x 1)) "test.scm")))
  (test-equal? "parse lambda with location" "lambda (test.scm)" (ast-lambda-debug-name parsed)))

(let ((parsed-def (parse-body (list (list 'define '(add1 x) '(+ x 1)) '(add1 5)) "math.scm")))
  (let ((lam-node (cadr (car (cadr parsed-def)))))
    (test-equal? "parse define with location" "add1 (math.scm)" (ast-lambda-debug-name lam-node))))

;; 3. Location string parsing tests
(test-equal? "parse-location-string file:line:col" '("cat.scm" 9 5) (parse-location-string "cat.scm:9:5"))
(test-equal? "parse-location-string file:line" '("math.scm" 12 0) (parse-location-string "math.scm:12"))
(test-equal? "parse-location-string file only" '("test.scm" 0 0) (parse-location-string "test.scm"))

(display "All source location unit tests passed successfully!\n")

(import (scheme base)
        (scheme write)
        (scheme cxr)
        (srfi 1)
        (parse)
        (desugar)
        (simplify)
        (contify)
        (anf)
        (analysis)
        (closure))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
         (display (string-append "FAIL: " name "\n"))
         (display "  Expected: ") (write expected) (newline)
         (display "  Actual:   ") (write actual) (newline)
         (error 'test_failed name))))

(define (assert-true val msg)
  (if (not val)
      (begin
        (display "FAIL: ")
        (display msg)
        (newline)
        (error "assertion failed" msg))
      #t))

;; Helper to run the pipeline
(define (compile-to-ast source)
  (closure-convert (analyze-ast (ast->anf (contify-ast (simplify-ast (desugar-ast (parse source))))))))

(define (find-lambda-by-params-length len ast)
  (cond
    ((not (pair? ast)) #f)
    ((and (eq? (car ast) 'Lambda) (= (length (cadr ast)) len))
     ast)
    (else
     (any (lambda (x) (find-lambda-by-params-length len x)) ast))))

(define (run-tests)
  (display "=== Running Closure Escape Optimization Tests ===")
  (newline)

  ;; 1. Simple test: pass a local lambda to a non-escaping parameter of a local procedure (not called or returned)
  (let* ((source '(Program ()
                           (letrec ((my-proc (lambda (x y) y)))
                             (letrec ((my-fn (lambda (z) (+ z 1))))
                               (my-proc my-fn 42)))))
         (ast (compile-to-ast source)))
    ;; Let's inspect the compiled AST.
    ;; my-fn has arity 1. Find its Lambda node in the output AST.
    (let ((my-fn-lambda (find-lambda-by-params-length 1 ast)))
      (assert-true my-fn-lambda "Found my-fn lambda in AST")
      (test-equal? "my-fn lambda escaping? flag is #f" #f (list-ref my-fn-lambda 5))))

  ;; 2. Counter-test: pass a local lambda to an escaping parameter of a local procedure
  (let* ((source '(Program ()
                           (letrec ((map (lambda (f xs)
                                           (cons f xs))))  ; f escapes here! (stored in pair)
                             (letrec ((my-fn (lambda (x) (+ x 1))))
                               (map my-fn '())))))
         (ast (compile-to-ast source)))
    ;; Under closure conversion, since my-fn escapes (passed to f which escapes in map),
    ;; it must be converted to MakeClosure and its Lambda lifted to LambdaLabel.
    ;; So, either the Lambda node is not found in the expression, or if it is (prior to conversion),
    ;; its escaping? flag is #t. Let's look for LambdaLabel in the lifted procedures.
    ;; Actually, we can check if my-fn-lambda's escaping? is #t.
    ;; Wait, if it has been closure-converted, the AST returned by `closure-convert` has:
    ;; `(Program (lifted-procs ...) (Letrec ... (MakeClosure ...)))`.
    ;; So the `Lambda` node for `my-fn` is NO LONGER inside the body of the Program.
    ;; It is lifted to a `LambdaLabel` at the top level!
    ;; Let's verify that a MakeClosure is generated for it.
    (letrec ((find-make-closure (lambda (e)
                                  (cond
                                    ((not (pair? e)) #f)
                                    ((eq? (car e) 'MakeClosure) #t)
                                    (else (any find-make-closure e))))))
      (assert-true (find-make-closure ast) "my-fn is heap-allocated as MakeClosure")))

  (display "All closure escape optimization tests passed successfully!\n"))

(run-tests)

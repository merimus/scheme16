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
        (macro))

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

(define (contains-var? ast val)
  (cond
    ((not (pair? ast)) (equal? ast val))
    ((and (eq? (car ast) 'Var) (equal? (cadr ast) val)) #t)
    (else (or (contains-var? (car ast) val)
              (contains-var? (cdr ast) val)))))

(define (compile-and-simplify source)
  (let* ((expanded (macro-expand source))
         (parsed (desugar-ast (parse expanded)))
         (alphatized (alpha-convert parsed '()))
         (anf-ast (ast->anf alphatized)))
    (analyze-escapes! anf-ast)
    (analyze-purity! anf-ast)
    (simplify-ast anf-ast)))

(define (run-tests)
  (display "=== Running Dead Code Elimination (DCE) Tests ===")
  (newline)

  ;; 1. Unused pure let binding should be eliminated
  (let ((result (compile-and-simplify
                 '(Program ()
                           (let ((x (+ 1 2)))
                             10)))))
    ;; Should simplify to just (Program () (Int 10))
    (test-equal? "unused pure binding is removed"
                 '(Program () (Int 10))
                 result))

  ;; 2. Unused impure let binding must be retained
  (let ((result (compile-and-simplify
                 '(Program ()
                           (let ((x (set-car! p 5)))
                             10)))))
    ;; Should retain the SetCar binding
    ;; (Program () (Let ((g16_... (SetCar (Var p) (Int 5)))) (Int 10)))
    ;; Check that it is a Let with SetCar as the value
    (assert-true (eq? (car (caddr result)) 'Let) "unused impure binding is retained"))

  ;; 3. Unused call to pure procedure in begin sequence should be eliminated
  (let ((result (compile-and-simplify
                 '(Program ()
                           (letrec ((pure-add (lambda (x y) (+ x y))))
                             (begin (pure-add 1 2) 20))))))
    ;; Since pure-add is pure, the begin statement (which desugars to (let ((unused-var (pure-add 1 2))) 20))
    ;; should have its call eliminated, resulting in just the body 20.
    ;; The letrec block should still contain pure-add if not pruned by lambda lifting (we only check the body).
    ;; Let's inspect the body of the Program / Letrec.
    ;; The simplified AST: (Program () (Letrec ((g_0 (Lambda ...))) (Int 20)))
    (test-equal? "unused pure procedure call is removed"
                 'Int
                 (car (caddr (caddr result)))))

  ;; 4. Unused call to impure procedure in begin sequence must be retained
  (let ((result (compile-and-simplify
                 '(Program ()
                           (letrec ((impure-mut (lambda (p v) (set-car! p v))))
                             (begin (impure-mut p 5) 20))))))
    ;; Since impure-mut is impure, the begin statement must be retained.
    ;; Simplified AST should contain the Let binding calling impure-mut.
    ;; (Program () (Letrec ((g_0 (Lambda ...))) (Let ((g_1 (App (Var g_0) ((Var p) (Int 5))))) (Int 20))))
    (assert-true (eq? (car (caddr (caddr result))) 'Let) "unused impure procedure call is retained"))

  ;; 5. Chained binding dependency propagation
  (let ((result (compile-and-simplify
                 '(Program ()
                           (let* ((a (fl+ x y))
                                  (b (fl+ a 3.0))
                                  (c (fl+ 4.0 5.0)))
                             b)))))
    ;; 'b' depends on 'a' (fl+ x y cannot be constant folded). 'c' is unused and pure.
    ;; 'c' should be pruned, while 'a' and 'b' must be kept.
    (assert-true (contains-var? result 'x) "x is referenced in active chain")
    (assert-true (contains-var? result 'y) "y is referenced in active chain")
    (assert-true (not (contains-var? result 4.0)) "c (4.0) was eliminated from AST"))

  (display "All DCE tests passed successfully!\n"))

(run-tests)

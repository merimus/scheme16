;; Interprocedural Escape Analysis Solver Unit Tests
(import (scheme base)
        (scheme write)
        (escape-analysis))

(define (assert-equal? name expected actual)
  (if (equal? expected actual)
      (begin
        (display "PASS: ")
        (display name)
        (newline))
      (begin
        (display "FAIL: ")
        (display name)
        (display " - expected: ")
        (write expected)
        (display ", got: ")
        (write actual)
        (newline)
        (error 'test-failure name))))

;; Test 1: Loop with accumulator pair that doesn't escape
;; (letrec ((loop (lambda (i p) (if (= i 0) (car p) (loop (- i 1) (cons (+ (car p) 1) 0)))))) (loop 10 (cons 0 0)))
(let* ((ast '(Program
              ((loop (Lambda (i p)
                       (If (Equal (Var i) (Int 0))
                           (Car (Var p))
                           (App (Var loop)
                                ((Minus (Var i) (Int 1))
                                 (Cons (Plus (Car (Var p)) (Int 1)) (Int 0))))))))
              (App (Var loop) ((Int 10) (Cons (Int 0) (Int 0))))))
       (result (analyze-escapes ast)))
  (assert-equal? "loop-acc-pair-car-only" 'no-escape (lookup-var-escape result 'p)))

;; Test 2: Accumulator pair returned from loop
(let* ((ast '(Program
              ((loop (Lambda (i p)
                       (If (Equal (Var i) (Int 0))
                           (Var p)
                           (App (Var loop)
                                ((Minus (Var i) (Int 1))
                                 (Cons (Plus (Car (Var p)) (Int 1)) (Int 0))))))))
              (App (Var loop) ((Int 10) (Cons (Int 0) (Int 0))))))
       (result (analyze-escapes ast)))
  (assert-equal? "loop-acc-pair-returned" 'global-escape (lookup-var-escape result 'p)))

;; Test 3: Multiple local pairs with cross-referencing
(let* ((ast '(Let ((a (Cons (Int 1) (Int 2))))
               (Let ((b (Cons (Int 3) (Int 4))))
                 (Let ((c (Cons (Var a) (Var b))))
                   (Plus (Car (Car (Var c))) (Cdr (Cdr (Var c))))))))
       (result (analyze-escapes ast)))
  (assert-equal? "cross-ref-c" 'no-escape (lookup-var-escape result 'c))
  (assert-equal? "cross-ref-b" 'no-escape (lookup-var-escape result 'b))
  (assert-equal? "cross-ref-a" 'no-escape (lookup-var-escape result 'a)))

;; Test 4: Stored in global table
(let* ((ast '(Program
              ((table (MakeVector (Int 10) (Int 0))))
              (Let ((p (Cons (Int 1) (Int 2))))
                (VectorSet! (Var table) (Int 0) (Var p)))))
       (result (analyze-escapes ast)))
  (assert-equal? "stored-in-global-vector" 'global-escape (lookup-var-escape result 'p)))

(display "All escape solver tests passed!\n")

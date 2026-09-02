;; Unit tests for Escape Analysis & Object Origin Tracking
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

;; Test 1: Simple non-escaping pair in local arithmetic
;; (let ((p (cons 1 2))) (+ (car p) (cdr p)))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (Plus (Car (Var p)) (Cdr (Var p)))))
       (result (analyze-escapes ast)))
  (assert-equal? "local-pair-no-escape" 'no-escape (lookup-var-escape result 'p)))

;; Test 2: Pair escaping via return
;; (let ((p (cons 1 2))) p)
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (Var p)))
       (result (analyze-escapes ast)))
  (assert-equal? "returned-pair-global-escape" 'global-escape (lookup-var-escape result 'p)))

;; Test 3: Pair with local mutation (set-car!) - mutated objects escape to preserve SSA integrity
;; (let ((p (cons 1 2))) (begin (set-car! p 10) (car p)))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (Begin ((SetCar (Var p) (Int 10))
                       (Car (Var p))))))
       (result (analyze-escapes ast)))
  (assert-equal? "mutated-local-pair-global-escape" 'global-escape (lookup-var-escape result 'p)))

;; Test 4: Pair escaping to unknown procedure call
;; (let ((p (cons 1 2))) (foo p))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (App (Var foo) ((Var p)))))
       (result (analyze-escapes ast)))
  (assert-equal? "unknown-call-global-escape" 'global-escape (lookup-var-escape result 'p)))

;; Test 5: Local vector allocation and indexing
;; (let ((v (make-vector 3 0))) (vector-ref v 1))
(let* ((ast '(Let ((v (MakeVector (Int 3) (Int 0))))
               (VectorRef (Var v) (Int 1))))
       (result (analyze-escapes ast)))
  (assert-equal? "local-vector-no-escape" 'no-escape (lookup-var-escape result 'v)))

;; Test 6: Nested non-escaping pairs
;; (let ((p1 (cons 1 2))) (let ((p2 (cons p1 3))) (cdr p2)))
(let* ((ast '(Let ((p1 (Cons (Int 1) (Int 2))))
               (Let ((p2 (Cons (Var p1) (Int 3))))
                 (Cdr (Var p2)))))
       (result (analyze-escapes ast)))
  (assert-equal? "nested-pair-p2-no-escape" 'no-escape (lookup-var-escape result 'p2))
  (assert-equal? "nested-pair-p1-no-escape" 'no-escape (lookup-var-escape result 'p1)))

;; Test 7: Nested pair where outer pair escapes
;; (let ((p1 (cons 1 2))) (let ((p2 (cons p1 3))) p2))
(let* ((ast '(Let ((p1 (Cons (Int 1) (Int 2))))
               (Let ((p2 (Cons (Var p1) (Int 3))))
                 (Var p2))))
       (result (analyze-escapes ast)))
  (assert-equal? "nested-escape-p2-global-escape" 'global-escape (lookup-var-escape result 'p2))
  (assert-equal? "nested-escape-p1-global-escape" 'global-escape (lookup-var-escape result 'p1)))

(display "All escape analysis unit tests passed!\n")

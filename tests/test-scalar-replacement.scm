;; Unit tests for Scalar Replacement of Aggregates (SRA)
(import (scheme base)
        (scheme write)
        (scalar-replacement))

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

;; Test 1: Replace non-escaping pair with scalar fields
;; Input: (let ((p (Cons (Int 10) (Int 20)))) (Plus (Car (Var p)) (Cdr (Var p))))
(let* ((ast '(Let ((p (Cons (Int 10) (Int 20))))
               (Plus (Car (Var p)) (Cdr (Var p)))))
       (result (scalar-replace-ast ast)))
  ;; Result should not contain any Cons, Car, or Cdr
  (assert-equal? "sra-pair-no-cons" #f (pair-contains-tag? result 'Cons))
  (assert-equal? "sra-pair-no-car" #f (pair-contains-tag? result 'Car))
  (assert-equal? "sra-pair-no-cdr" #f (pair-contains-tag? result 'Cdr)))

;; Test 2: Replace multiple distinct non-escaping pairs
;; Input: (let ((p1 (Cons (Int 1) (Int 2)))) (let ((p2 (Cons (Int 3) (Int 4)))) (Plus (Plus (Car (Var p1)) (Cdr (Var p1))) (Plus (Car (Var p2)) (Cdr (Var p2))))))
(let* ((ast '(Let ((p1 (Cons (Int 1) (Int 2))))
               (Let ((p2 (Cons (Int 3) (Int 4))))
                 (Plus (Plus (Car (Var p1)) (Cdr (Var p1)))
                       (Plus (Car (Var p2)) (Cdr (Var p2)))))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-multi-pair-no-cons" #f (pair-contains-tag? result 'Cons))
  (assert-equal? "sra-multi-pair-no-car" #f (pair-contains-tag? result 'Car)))

;; Test 3: Do NOT replace escaping pair
;; Input: (let ((p (Cons (Int 1) (Int 2)))) (Var p))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (Var p)))
       (result (scalar-replace-ast ast)))
  ;; Cons must remain because p escapes
  (assert-equal? "sra-escaping-pair-preserved" #t (pair-contains-tag? result 'Cons)))

;; Test 4: Mutated pair is preserved as real heap object
;; Input: (let ((p (Cons (Int 1) (Int 2)))) (Begin ((SetCar (Var p) (Int 99)) (Car (Var p)))))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (Begin ((SetCar (Var p) (Int 99))
                       (Car (Var p))))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-mutated-pair-cons-preserved" #t (pair-contains-tag? result 'Cons))
  (assert-equal? "sra-mutated-pair-setcar-preserved" #t (pair-contains-tag? result 'SetCar)))

;; Test 5: Replace small non-escaping vector
;; Input: (let ((v (MakeVector (Int 3) (Int 42)))) (Plus (VectorRef (Var v) (Int 1)) (VectorLength (Var v))))
(let* ((ast '(Let ((v (MakeVector (Int 3) (Int 42))))
               (Plus (VectorRef (Var v) (Int 1))
                     (VectorLength (Var v)))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-vector-no-makevector" #f (pair-contains-tag? result 'MakeVector))
  (assert-equal? "sra-vector-no-vectorref" #f (pair-contains-tag? result 'VectorRef))
  (assert-equal? "sra-vector-no-vectorlength" #f (pair-contains-tag? result 'VectorLength)))

;; Test 6: Pair used as a whole argument is preserved
;; Input: (let ((p (Cons (Int 1) (Int 2)))) (App (Var foo) ((Var p))))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (App (Var foo) ((Var p)))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-whole-pair-arg-preserved" #t (pair-contains-tag? result 'Cons)))

;; Test 7: Pair used in Eq comparison is preserved
;; Input: (let ((p1 (Cons (Int 1) (Int 2)))) (let ((p2 (Cons (Int 3) (Int 4)))) (Eq (Var p1) (Var p2))))
(let* ((ast '(Let ((p1 (Cons (Int 1) (Int 2))))
               (Let ((p2 (Cons (Int 3) (Int 4))))
                 (Eq (Var p1) (Var p2)))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-eq-pair-preserved" #t (pair-contains-tag? result 'Cons)))

;; Test 8: Vector with dynamic index is preserved
;; Input: (let ((v (MakeVector (Int 3) (Int 42)))) (VectorRef (Var v) (Var i)))
(let* ((ast '(Let ((v (MakeVector (Int 3) (Int 42))))
               (VectorRef (Var v) (Var i))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-dynamic-vector-preserved" #t (pair-contains-tag? result 'MakeVector)))

;; Test 9: Pair captured by Lambda (even via Car/Cdr) is preserved because it escapes into closure
;; Input: (let ((p (Cons (Int 1) (Int 2)))) (Lambda () (Car (Var p))))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (Lambda () (Car (Var p)))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-closure-captured-pair-preserved" #t (pair-contains-tag? result 'Cons)))

;; Test 10: Vector captured by Lambda is preserved because it escapes into closure
;; Input: (let ((v (MakeVector (Int 3) (Int 42)))) (Lambda () (VectorRef (Var v) (Int 0))))
(let* ((ast '(Let ((v (MakeVector (Int 3) (Int 42))))
               (Lambda () (VectorRef (Var v) (Int 0)))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-closure-captured-vector-preserved" #t (pair-contains-tag? result 'MakeVector)))

;; Test 11: Pair in Lambda where variable is shadowed by parameter does NOT prevent SRA of outer pair
;; Input: (let ((p (Cons (Int 1) (Int 2)))) (Begin ((Lambda (p) (Car (Var p))) (Car (Var p)))))
(let* ((ast '(Let ((p (Cons (Int 1) (Int 2))))
               (Begin ((Lambda (p) (Car (Var p)))
                       (Car (Var p))))))
       (result (scalar-replace-ast ast)))
  (assert-equal? "sra-shadowed-lambda-param-allows-sra" #f (pair-contains-tag? result 'Cons)))

(display "All scalar replacement unit tests passed!\n")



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

;; 1. If constant folding
(test-equal? "If true folds to consequent" '(Int 1) (simplify-ast '(If (Bool #t) (Int 1) (Int 2))))
(test-equal? "If false folds to alternate" '(Int 2) (simplify-ast '(If (Bool #f) (Int 1) (Int 2))))
(test-equal? "If non-boolean constant folds to consequent" '(Int 1) (simplify-ast '(If (Int 5) (Int 1) (Int 2))))

;; 2. Math constant folding
(test-equal? "Plus folds" '(Int 5) (simplify-ast '(Plus (Int 2) (Int 3))))
(test-equal? "Minus folds" '(Int 6) (simplify-ast '(Minus (Int 10) (Int 4))))
(test-equal? "Times folds" '(Int 12) (simplify-ast '(Times (Int 3) (Int 4))))

;; 3. Comparison constant folding
(test-equal? "Less true folds" '(Bool #t) (simplify-ast '(Less (Int 3) (Int 5))))
(test-equal? "Less false folds" '(Bool #f) (simplify-ast '(Less (Int 5) (Int 3))))
(test-equal? "Equal true folds" '(Bool #t) (simplify-ast '(Equal (Int 4) (Int 4))))
(test-equal? "Equal false folds" '(Bool #f) (simplify-ast '(Equal (Int 4) (Int 5))))

;; 4. Eq constant folding
(test-equal? "Eq identical Int folds to true" '(Bool #t) (simplify-ast '(Eq (Int 3) (Int 3))))
(test-equal? "Eq different Int folds to false" '(Bool #f) (simplify-ast '(Eq (Int 3) (Int 4))))
(test-equal? "Eq identical LitSym folds to true" '(Bool #t) (simplify-ast '(Eq (LitSym foo) (LitSym foo))))
(test-equal? "Eq different LitSym folds to false" '(Bool #f) (simplify-ast '(Eq (LitSym foo) (LitSym bar))))

;; 5. Predicates constant folding
(test-equal? "NullP Null folds to true" '(Bool #t) (simplify-ast '(NullP (Null))))
(test-equal? "NullP Int folds to false" '(Bool #f) (simplify-ast '(NullP (Int 5))))
(test-equal? "PairP Cons folds to true" '(Bool #t) (simplify-ast '(PairP (Cons (Int 1) (Null)))))
(test-equal? "PairP Null folds to false" '(Bool #f) (simplify-ast '(PairP (Null))))

(display "All constant folding tests passed successfully!\n")

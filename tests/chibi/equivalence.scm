;; R7RS Equivalence Predicates Compliance Tests
(test-begin "equivalence predicates")

;; 1. eq? compliance
(test-assert "eq? same symbols" (eq? 'a 'a))
(test-assert "eq? different symbols" (not (eq? 'a 'b)))
(test-assert "eq? same booleans #t" (eq? #t #t))
(test-assert "eq? same booleans #f" (eq? #f #f))
(test-assert "eq? different booleans" (not (eq? #t #f)))
(test-assert "eq? same integers" (eq? 142 142))
(test-assert "eq? different integers" (not (eq? 142 143)))
(test-assert "eq? empty lists" (eq? '() '()))
(test-assert "eq? same heap-pairs reference" 
             (let ((p (cons 1 2)))
               (eq? p p)))
(test-assert "eq? different heap-pairs same values" 
             (not (eq? (cons 1 2) (cons 1 2))))
(test-assert "eq? same heap-strings reference"
             (let ((s "hello"))
               (eq? s s)))
(test-assert "eq? same heap-vectors reference"
             (let ((v (make-vector 2 #t)))
               (eq? v v)))

;; 2. eqv? compliance
(test-assert "eqv? same symbols" (eqv? 'a 'a))
(test-assert "eqv? different symbols" (not (eqv? 'a 'b)))
(test-assert "eqv? same booleans" (eqv? #t #t))
(test-assert "eqv? same integers" (eqv? 1000 1000))
(test-assert "eqv? exact vs inexact" (not (eqv? 1 1.0)))
(test-assert "eqv? same flonums" (eqv? 3.14 3.14))
(test-assert "eqv? different flonums" (not (eqv? 3.14 2.71)))
(test-assert "eqv? empty lists" (eqv? '() '()))
(test-assert "eqv? different pairs" (not (eqv? (cons 1 2) (cons 1 2))))

;; 3. equal? compliance
(test-assert "equal? identical symbols" (equal? 'a 'a))
(test-assert "equal? identical booleans" (equal? #t #t))
(test-assert "equal? identical integers" (equal? 12345 12345))
(test-assert "equal? identical flonums" (equal? 99.99 99.99))
(test-assert "equal? identical strings" (equal? "hello" "hello"))
(test-assert "equal? different strings" (not (equal? "hello" "world")))
(test-assert "equal? identical pairs" (equal? (cons 1 2) (cons 1 2)))
(test-assert "equal? different pairs" (not (equal? (cons 1 2) (cons 1 3))))
(test-assert "equal? deep nested list" 
             (equal? '(a "str" (3.14 . #t) ()) 
                     '(a "str" (3.14 . #t) ())))
(test-assert "equal? different deep lists"
             (not (equal? '(a "str" (3.14 . #t) ()) 
                          '(a "str" (3.14 . #f) ()))))

(test-end "equivalence predicates")

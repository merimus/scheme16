(import (scheme base)
        (scheme write)
        (scheme time))

(define (assert-true msg cond-val)
  (if cond-val
      (begin (display "PASS: ") (display msg) (newline))
      (begin (display "FAIL: ") (display msg) (newline) (error "Test failed" msg))))

(define (assert-false msg cond-val)
  (assert-true msg (not cond-val)))

(display "=== Running Fast Equal? Unit & Stress Tests ===\n")

;; 1. Basic equality across types
(assert-true "equal? fixnums" (equal? 42 42))
(assert-false "equal? diff fixnums" (equal? 42 43))
(assert-true "equal? symbols" (equal? 'foo 'foo))
(assert-false "equal? diff symbols" (equal? 'foo 'bar))
(assert-true "equal? strings" (equal? "hello" "hello"))
(assert-false "equal? diff strings" (equal? "hello" "world"))
(assert-true "equal? pairs" (equal? (cons 1 2) (cons 1 2)))
(assert-true "equal? vectors" (equal? (vector 1 2 3) (vector 1 2 3)))
(assert-false "equal? diff vectors" (equal? (vector 1 2 3) (vector 1 2 4)))
(assert-true "equal? bytevectors" (equal? (bytevector 1 2 3) (bytevector 1 2 3)))
(assert-false "equal? diff bytevectors" (equal? (bytevector 1 2 3) (bytevector 1 2 4)))

;; 2. Deeply nested linear list (depth 500)
(define (make-deep-list n val)
  (let loop ((i n) (acc val))
    (if (<= i 0) acc (loop (- i 1) (list acc)))))

(let ((d1 (make-deep-list 500 'leaf))
      (d2 (make-deep-list 500 'leaf))
      (d3 (make-deep-list 500 'other)))
  (assert-true "deep nested list equal" (equal? d1 d2))
  (assert-false "deep nested list diff leaf" (equal? d1 d3)))

;; 3. Shared DAG structure
(define (make-dag depth)
  (let loop ((i depth) (node 'leaf))
    (if (<= i 0) node (loop (- i 1) (cons node node)))))

(let ((dag1 (make-dag 16))
      (dag2 (make-dag 16)))
  (assert-true "dag structures equal" (equal? dag1 dag2)))

;; 4. Cyclic list structures
(let ((c1 (list 1 2 3))
      (c2 (list 1 2 3)))
  (set-cdr! (cddr c1) c1)
  (set-cdr! (cddr c2) c2)
  (assert-true "cyclic lists equal" (equal? c1 c2)))

(let ((c1 (list 1 2 3))
      (c2 (list 1 2 4)))
  (set-cdr! (cddr c1) c1)
  (set-cdr! (cddr c2) c2)
  (assert-false "diff cyclic lists" (equal? c1 c2)))

;; 5. Cyclic vector structures
(let ((v1 (vector 1 2 #f))
      (v2 (vector 1 2 #f)))
  (vector-set! v1 2 v1)
  (vector-set! v2 2 v2)
  (assert-true "cyclic vectors equal" (equal? v1 v2)))

(display "All Fast Equal? tests completed successfully!\n")

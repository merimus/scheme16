(import (scheme base) (scheme write))

;; Micro-benchmark & correctness validation for multi-variable register allocation

;; 1. Function with 3 live variables across a computation
(define (three-vars a b c)
  (let ((x (+ a b))
        (y (+ b c))
        (z (+ a c)))
    (+ x (+ y z))))

;; 2. Function with 5 live variables simultaneously
(define (five-vars a b c d e)
  (let ((v1 (+ a 1))
        (v2 (+ b 2))
        (v3 (+ c 3))
        (v4 (+ d 4))
        (v5 (+ e 5)))
    (+ v1 (+ v2 (+ v3 (+ v4 v5))))))

;; 3. Loop with 3 accumulator variables
(define (loop-three-acc n)
  (let loop ((i n) (acc1 0) (acc2 0))
    (if (= i 0)
        (+ acc1 acc2)
        (loop (- i 1) (+ acc1 1) (+ acc2 2)))))

;; 4. Loop with GC trigger preserving multi-register values
(define (gc-preservation-test)
  (let ((a (cons 10 20))
        (b (cons 30 40))
        (c (cons 50 60)))
    (collect-garbage 'major #f)
    (and (= (car a) 10)
         (= (cdr b) 40)
         (= (car c) 50))))

;; Runner
(let ((r1 (three-vars 10 20 30))
      (r2 (five-vars 1 2 3 4 5))
      (r3 (loop-three-acc 1000))
      (r4 (gc-preservation-test)))
  (display "three-vars (expected 120): ")
  (write r1)
  (newline)
  (display "five-vars (expected 30): ")
  (write r2)
  (newline)
  (display "loop-three-acc (expected 3000): ")
  (write r3)
  (newline)
  (display "gc-preservation (expected #t): ")
  (write r4)
  (newline)
  (if (and (= r1 120) (= r2 30) (= r3 3000) (eq? r4 #t))
      (display "PASS: micro-register-pressure tests passed!\n")
      (begin
        (display "FAIL: unexpected results!\n")
        (error 'micro-register-pressure-failed))))

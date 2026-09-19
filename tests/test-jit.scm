(import (scheme base)
        (scheme write)
        (codegen jit))

(define (assert-eq label actual expected)
  (if (equal? actual expected)
      (begin
        (display "PASS: ")
        (display label)
        (display " == ")
        (write actual)
        (newline))
      (begin
        (display "FAIL: ")
        (display label)
        (display " expected ")
        (write expected)
        (display " but got ")
        (write actual)
        (newline)
        (error "JIT assertion failed" label))))

(display "=== Running In-Memory JIT Evaluation Engine (jit-eval) Tests ===\n")

;; 1. Arithmetic & Primitives
(assert-eq "jit-eval arithmetic (+ 40 2)"
           (jit-eval '(+ 40 2))
           42)

;; 2. Tail-recursive loop
(assert-eq "jit-eval tail-recursive factorial(10)"
           (jit-eval '(letrec ((fact (lambda (n acc)
                                       (if (= n 0)
                                           acc
                                           (fact (- n 1) (* acc n))))))
                        (fact 10 1)))
           3628800)

;; 3. Closures & Higher-order procedures
(assert-eq "jit-eval closures ((make-adder 100) 23)"
           (jit-eval '(let ((make-adder (lambda (k) (lambda (x) (+ x k)))))
                        ((make-adder 100) 23)))
           123)

;; 4. Heap allocation and Minor/Major GC inside JIT code
(assert-eq "jit-eval heap allocation across Minor & Major GC"
           (jit-eval '(let ((lst (list 10 20 30 40 50)))
                        (collect-garbage 'minor)
                        (collect-garbage 'major)
                        (+ (car lst) (car (cdr (cdr lst))))))
           40)

;; 5. Deep literal list (> 64 pairs) evacuation from JIT arena (R5)
(let* ((deep-lit (let loop ((i 100) (acc '()))
                   (if (= i 0)
                       acc
                       (loop (- i 1) (cons (string-append "item-" (number->string i)) acc)))))
       (res (jit-eval (list 'quote deep-lit))))
  (assert-eq "jit-eval deep literal list (length 100) tail element"
             (list-ref res 99)
             "item-100"))

(display "=== ALL IN-MEMORY JIT EVALUATION TESTS PASSED! ===\n")

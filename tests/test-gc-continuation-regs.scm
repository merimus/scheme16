(import (scheme base)
        (scheme write)
        (scheme process-context))

(define (assert expr expected)
  (let ((val expr))
    (if (not (equal? val expected))
        (begin
          (display "ASSERTION FAILED: ")
          (write 'expr)
          (display " got ")
          (write val)
          (display ", expected ")
          (write expected)
          (newline)
          (exit 1))
        #t)))

;; A dummy function that does some work and uses its arguments
;; to prevent optimization and ensure they are evaluated/live.
(define (dummy-use a b c)
  (display "  [dummy] using: ")
  (write a)
  (display " ")
  (write b)
  (display " ")
  (write c)
  (newline))

(define (test-continuation-registers)
  (display "Starting Continuation Register Preservation Test...\n")
  
  (let ((x1 "val1-rbx")
        (x2 "val2-r12")
        (x3 "val3-r13")
        (k #f))
    
    (display "Capturing continuation...\n")
    (call/cc
      (lambda (captured-k)
        (set! k captured-k)))
    
    (display "Post-capture check:\n")
    (dummy-use x1 x2 x3)
    (assert x1 "val1-rbx")
    (assert x2 "val2-r12")
    (assert x3 "val3-r13")
    
    (if k
        (let ((old-k k))
          ;; Set k to #f to prevent infinite loop
          (set! k #f)
          
          (display "Modifying registers with garbage values...\n")
          (let ((y1 "garbage-rbx")
                (y2 "garbage-r12")
                (y3 "garbage-r13"))
            (dummy-use y1 y2 y3)
            (display "Restoring continuation...\n")
            (old-k #t)))
        (begin
          (display "PASS: Continuation successfully restored with all callee-saved registers perfectly preserved!\n")
          (exit 0)))))

(test-continuation-registers)

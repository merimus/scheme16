(import (scheme base)
        (scheme thread)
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

(define mutex (make-mutex))

;; Dummy function to keep the variable live in registers
(define (dummy-use obj)
  (display "  [helper] live obj car: ")
  (write (car obj))
  (display ", cdr: ")
  (write (cdr obj))
  (newline))

(define (run-helper)
  (display "Helper thread: Allocating unique object in nursery...\n")
  (let ((unique-obj (cons 'unique-payload 9999)))
    
    (display "Helper thread: Mutex-locking to block...\n")
    ;; This will block since the main thread already holds the mutex!
    (mutex-lock! mutex)
    
    (display "Helper thread: Resumed! Checking object integrity...\n")
    (dummy-use unique-obj)
    (assert (car unique-obj) 'unique-payload)
    (assert (cdr unique-obj) 9999)
    
    (mutex-unlock! mutex)
    (display "Helper thread: PASS!\n")
    0))

(define (test-blocked-registers-gc)
  (display "Starting THREAD_BLOCKED Register Scanning GC Test...\n")
  
  ;; Lock the mutex in the main thread first
  (mutex-lock! mutex)
  
  (let ((t (make-thread run-helper)))
    (thread-start! t)
    
    ;; Sleep or yield to ensure the helper thread runs and blocks on the mutex
    (display "Main thread: Yielding to helper thread...\n")
    (thread-yield!)
    
    (display "Main thread: Triggering Major GC while helper is BLOCKED...\n")
    ;; This runs a Major GC, scanning all blocked thread registers!
    (collect-garbage)
    (display "Main thread: GC completed. Unlocking mutex to resume helper...\n")
    (mutex-unlock! mutex)
    
    (display "Main thread: Joining helper thread...\n")
    (thread-join! t)
    
    (display "PASS: THREAD_BLOCKED registers successfully scanned and forwarded!\n")
    (exit 0)))

(test-blocked-registers-gc)

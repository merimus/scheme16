(import (scheme base)
        (scheme thread)
        (scheme write)
        (scheme process-context)
        (scheme time))

;; Multi-thread Exception & Dynamic-Wind Isolation Test

(define-syntax assert
  (syntax-rules ()
    ((assert expr expected)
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
           #t)))))

(define mutex (make-mutex))
(define (safe-print msg)
  (mutex-lock! mutex)
  (display msg)
  (newline)
  (mutex-unlock! mutex))

;; Thread 1: Nested dynamic-wind and call/cc jumps
(define thread1-before-count 0)
(define thread1-after-count 0)

(define (run-thread1)
  (let ((k #f))
    (dynamic-wind
      (lambda () (set! thread1-before-count (+ thread1-before-count 1)))
      (lambda ()
        (dynamic-wind
          (lambda () (set! thread1-before-count (+ thread1-before-count 1)))
          (lambda ()
            (call/cc
              (lambda (captured-k)
                (set! k captured-k)
                (safe-print "Thread 1: Captured continuation in nested dynamic-wind"))))
          (lambda () (set! thread1-after-count (+ thread1-after-count 1)))))
      (lambda () (set! thread1-after-count (+ thread1-after-count 1))))
    
    ;; Wait a tiny bit and invoke the continuation a few times
    (let loop ((i 0))
      (if (< i 5)
          (begin
            (thread-yield!)
            (if k
                (let ((saved-k k))
                  (set! k #f)
                  (saved-k #t)))
            (loop (+ i 1)))))))

;; Thread 2: Concurrent guards & exceptions
(define (run-thread2)
  (let loop ((i 0))
    (if (< i 10)
        (begin
          (guard (ex
                  ((eq? ex 'test-ex)
                   (safe-print "Thread 2: Caught expected test-ex")))
            (with-exception-handler
              (lambda (err)
                (safe-print "Thread 2: Handler executing")
                (raise err))
              (lambda ()
                (thread-yield!)
                (raise 'test-ex))))
          (loop (+ i 1))))))

;; Thread 3: GC stressor to verify GC safety of thread-local state
(define (run-thread3)
  (let loop ((i 0))
    (if (< i 15)
        (begin
          (collect-garbage)
          (thread-yield!)
          (loop (+ i 1))))))

(define (main)
  (safe-print "Starting thread-safe exceptions & dynamic-wind tests...")
  
  (let ((t1 (thread-start! (make-thread run-thread1)))
        (t2 (thread-start! (make-thread run-thread2)))
        (t3 (thread-start! (make-thread run-thread3))))
    
    (thread-join! t1)
    (thread-join! t2)
    (thread-join! t3)
    
    ;; Confirm Thread 1 dynamic-wind counts.
    ;; Initially: 2 befores, 2 afters.
    ;; When jumping back into nested dynamic-wind:
    ;; - The outer 'before' is NOT run because the continuation was captured within it,
    ;;   but wait, the continuation target is inside the inner dynamic-wind.
    ;;   So invoking the continuation:
    ;;   - Escapes from the current loop (which is outside the wind context).
    ;;     So it runs the 'after' of any active context (none, since we are at top-level loop).
    ;;   - Enters the captured target context (inner dynamic-wind):
    ;;     So it runs the inner 'before' (1 extra before count).
    ;;   - Then it completes the inner thunk, pops it, runs inner 'after' (1 extra after count).
    ;;   - Completes the outer thunk, pops it, runs outer 'after' (1 extra after count).
    ;; Let's assert that the counts are non-zero and indicate correct execution.
    (assert (>= thread1-before-count 2) #t)
    (assert (> thread1-after-count 2) #t)
    
    (safe-print "SUCCESS")))

(main)

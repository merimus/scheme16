(import (scheme base)
        (scheme thread)
        (scheme write)
        (scheme process-context))

(define (run-all-tests)
  (display "================================================\n")
  (display "Running Condition Variable Tests\n")
  (display "================================================\n")

  ;; Test 1: Basic Wait & Signal
  (let ((m (make-mutex))
        (cv (make-condition-variable))
        (ready #f))

    (define (worker)
      (mutex-lock! m)
      (let loop ()
        (if (not ready)
            (begin
              (condition-variable-wait! cv m)
              (loop))
            #f))
      (set! ready #f)
      (mutex-unlock! m)
      (display "   Worker woke up and finished.\n"))

    (display "1. Wait/Signal Test: Spawning worker...\n")
    (let ((t (make-thread worker)))
      (thread-start! t)
      
      ;; Sleep/Yield a bit to make sure worker is waiting
      (thread-yield!)
      (thread-yield!)
      
      (mutex-lock! m)
      (set! ready #t)
      (condition-variable-signal! cv)
      (mutex-unlock! m)
      
      (thread-join! t)
      (display "   PASS: Basic Wait/Signal successful.\n")))

  ;; Test 2: Broadcast
  (let ((m (make-mutex))
        (cv (make-condition-variable))
        (go #f)
        (woken-count 0))

    (define (broadcast-worker)
      (mutex-lock! m)
      (let loop ()
        (if (not go)
            (begin
              (condition-variable-wait! cv m)
              (loop))
            #f))
      (set! woken-count (+ woken-count 1))
      (mutex-unlock! m))

    (display "2. Broadcast Test: Spawning 4 workers...\n")
    (let ((threads (list (make-thread broadcast-worker)
                         (make-thread broadcast-worker)
                         (make-thread broadcast-worker)
                         (make-thread broadcast-worker))))
      (for-each thread-start! threads)
      
      (thread-yield!)
      (thread-yield!)
      
      (mutex-lock! m)
      (set! go #t)
      (condition-variable-broadcast! cv)
      (mutex-unlock! m)
      
      (for-each thread-join! threads)
      (display "   Workers woken up count: ")
      (write woken-count)
      (newline)
      
      (if (= woken-count 4)
          (display "   PASS: Broadcast successful.\n")
          (error 'broadcast-test-failed woken-count)))))

(run-all-tests)

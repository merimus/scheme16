(import (scheme base) (scheme thread) (scheme write))

(define (test-threads)
  (display "Running Native Threading Tests...\n")
  
  (let ((m (make-mutex))
        (counter 0)
        (iterations 100000))
        
    (define (worker)
      (let loop ((i 0))
        (if (< i iterations)
            (begin
              (mutex-lock! m)
              (set! counter (+ counter 1))
              (mutex-unlock! m)
              (loop (+ i 1))))))
              
    (display "Spawning thread 1 and thread 2...\n")
    (let ((t1 (make-thread worker))
          (t2 (make-thread worker)))
          
      (thread-start! t1)
      (thread-start! t2)
      
      (display "Waiting for threads to complete...\n")
      (thread-join! t1)
      (thread-join! t2)
      
      (display "Final counter value: ")
      (write counter)
      (newline)
      
      (if (= counter (* iterations 2))
          (display "Test Passed: Mutex synchronization works.\n")
          (begin
            (display "Test Failed: Expected ")
            (write (* iterations 2))
            (display ", got ")
            (write counter)
            (newline)
            (exit 1)))))

  ;; Test GC during concurrent thread execution
  (let ((m (make-mutex))
        (gc-triggered? #f))
        
    (define (allocating-worker)
      (let loop ((i 0))
        (if (< i 50000)
            (begin
              ;; Allocate a vector in nursery
              (make-vector 10 'dummy)
              (loop (+ i 1))))))
              
    (display "Running GC stress tests with concurrent threads...\n")
    (let ((t1 (make-thread allocating-worker))
          (t2 (make-thread allocating-worker)))
      (thread-start! t1)
      (thread-start! t2)
      
      ;; Coordinator thread triggers explicit GC cycles while workers are active!
      (collect-garbage)
      (collect-garbage)
      (collect-garbage)
      
      (thread-join! t1)
      (thread-join! t2)
      (display "Test Passed: Concurrent GC cycles completed successfully.\n")))

  (display "All Native Threading Tests Passed successfully!\n"))

(test-threads)

(import (scheme base)
        (scheme thread)
        (scheme write)
        (scheme process-context)
        (scheme time))

(define (string->number str)
  (let loop ((chars (string->list str)) (n 0))
    (if (null? chars)
        n
        (loop (cdr chars) (+ (* n 10) (- (char->integer (car chars)) 48))))))

(define (run-all-tests threads-count)
  (display "================================================\n")
  (display "Running Threading Tests with ")
  (write threads-count)
  (display " Threads\n")
  (display "================================================\n")
  
  ;; Test 1: Mutex Synchronization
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
              
    (display "1. Mutex Sync Test: Spawning workers...\n")
    (let ((threads (let loop ((i 0) (lst '()))
                     (if (< i threads-count)
                         (loop (+ i 1) (cons (make-thread worker) lst))
                         lst))))
      (for-each thread-start! threads)
      (for-each thread-join! threads)
      
      (display "   Final counter value: ")
      (write counter)
      (newline)
      
      (if (= counter (* iterations threads-count))
          (display "   PASS: Mutex synchronization works.\n")
          (begin
            (display "   FAIL: Expected ")
            (write (* iterations threads-count))
            (display ", got ")
            (write counter)
            (newline)
            (error 'mutex-sync-failed counter)))))

  ;; Test 2: GC Stress Test
  (let ((gc-triggered? #f))
    (define (allocating-worker)
      (let loop ((i 0))
        (if (< i 50000)
            (begin
              (make-vector 10 'dummy)
              (loop (+ i 1))))))
              
    (display "2. GC Stress Test: Spawning allocating workers...\n")
    (let ((threads (let loop ((i 0) (lst '()))
                     (if (< i threads-count)
                         (loop (+ i 1) (cons (make-thread allocating-worker) lst))
                         lst))))
      (for-each thread-start! threads)
      
      (collect-garbage)
      (collect-garbage)
      (collect-garbage)
      
      (for-each thread-join! threads)
      (display "   PASS: Concurrent GC stress test passed.\n"))))

(let ((args (command-line)))
  (let ((threads-count (if (>= (length args) 2)
                           (string->number (cadr args))
                           2)))
    (run-all-tests threads-count)))

(import (scheme base)
        (scheme thread)
        (scheme write)
        (scheme time))

(define (sleep-1sec)
  (let ((start (current-second)))
    (let loop ()
      (if (fl< (fl- (current-second) start) 1.0)
          (loop)
          #f))))

(define (run-test)
  (display "Starting Callee-Saved Register Corruption Test...\n")
  
  ;; Create a bytevector in the nursery
  (let ((bv (make-bytevector 10 99))) ; Initialized with 99
    
    (define (writer-thread-fn)
      (display "Writer thread: Sleeping for 1 second...\n")
      (sleep-1sec)
      
      (display "Writer thread: Triggering GC...\n")
      (collect-garbage)
      (display "Writer thread: GC completed. Writing to FIFO...\n")
      
      ;; Open FIFO for writing and write a byte
      (let ((fd (sys-open "build/test_fifo" 1 0))) ; O_WRONLY = 1
        (if (< fd 0)
            (begin
              (display "Writer thread: Failed to open FIFO!\n")
              (error 'fifo-open-failed))
            (begin
              (let ((buf (make-bytevector 1 65))) ; 'A' = 65
                (sys-write fd buf 0 1)
                (sys-close fd)
                (display "Writer thread: Wrote byte 'A' to FIFO and closed.\n")))))
      0)
    
    (let ((t (make-thread writer-thread-fn)))
      (thread-start! t)
      
      (display "Main thread: Blocking on sys-read from stdin...\n")
      ;; sys-read fd bv offset count. stdin is fd 0.
      (let ((n (sys-read 0 bv 0 1)))
        (display "Main thread: sys-read returned ")
        (write n)
        (newline)
        
        (let ((val (bytevector-u8-ref bv 0)))
          (display "Main thread: Byte 0 of bv is ")
          (write val)
          (newline)
          
          (thread-join! t)
          
          (if (= val 65)
              (begin
                (display "PASS: Bytevector correctly updated to 65.\n"))
              (begin
                (display "FAIL: Bytevector contains stale value: ")
                (write val)
                (newline)
                (error 'test-failed val))))))))

(run-test)

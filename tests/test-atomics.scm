(import (scheme base)
        (scheme write)
        (scheme process-context))

(define (assert-eq desc expected actual)
  (if (equal? expected actual)
      (begin
        (display "PASS: ")
        (display desc)
        (newline))
      (begin
        (display "FAIL: ")
        (display desc)
        (display " - expected ")
        (write expected)
        (display " but got ")
        (write actual)
        (newline)
        (exit 1))))

;; 1. CPU Synchronization Instructions
(display "=== 1. Testing CPU Synchronization Instructions ===\n")
(cpu-pause!)
(cpu-pause)
(cpu-mfence!)
(cpu-mfence)
(cpu-sfence!)
(cpu-lfence!)
(display "PASS: cpu-pause!, cpu-mfence!, cpu-sfence!, cpu-lfence! executed cleanly\n")

;; 2. Atomic Load and Store on Vectors
(display "=== 2. Testing atomic-load and atomic-store! on Vectors ===\n")
(let ((v (vector 42)))
  (assert-eq "atomic-load with 1 arg" 42 (atomic-load v))
  (assert-eq "atomic-load with 2 args" 42 (atomic-load v 0))
  (atomic-store! v 100)
  (assert-eq "atomic-load after atomic-store! (2 args)" 100 (atomic-load v))
  (assert-eq "vector-ref after atomic-store!" 100 (vector-ref v 0))
  (atomic-store! v 0 200)
  (assert-eq "atomic-load after atomic-store! (3 args)" 200 (atomic-load v 0))
  (assert-eq "vector-ref after atomic-store! (3 args)" 200 (vector-ref v 0)))

(let ((v2 (vector 10 20 30)))
  (assert-eq "atomic-load element 1" 20 (atomic-load v2 1))
  (atomic-store! v2 1 999)
  (assert-eq "atomic-load element 1 after store" 999 (atomic-load v2 1))
  (assert-eq "vector element 0 untouched" 10 (vector-ref v2 0))
  (assert-eq "vector element 1 updated" 999 (vector-ref v2 1))
  (assert-eq "vector element 2 untouched" 30 (vector-ref v2 2)))

;; 3. Atomic Load and Store on Bytevectors
(display "=== 3. Testing atomic-load and atomic-store! on Bytevectors ===\n")
(let ((bv (make-bytevector 32 0)))
  (assert-eq "initial bv load slot 0" 0 (atomic-load bv 0))
  (atomic-store! bv 0 12345)
  (assert-eq "bv load slot 0 after store" 12345 (atomic-load bv 0))
  (atomic-store! bv 8 67890)
  (assert-eq "bv load slot 8" 67890 (atomic-load bv 8))
  (assert-eq "bv load slot 0 still intact" 12345 (atomic-load bv 0)))

;; 4. Atomic Fetch-and-Add (atomic-fetch-add!)
(display "=== 4. Testing atomic-fetch-add! ===\n")
(let ((v (vector 0)))
  (assert-eq "fetch-add 1 (2 args)" 0 (atomic-fetch-add! v 1))
  (assert-eq "val is now 1" 1 (vector-ref v 0))
  (assert-eq "fetch-add 5 (2 args)" 1 (atomic-fetch-add! v 5))
  (assert-eq "val is now 6" 6 (vector-ref v 0))
  (assert-eq "fetch-add 10 (3 args)" 6 (atomic-fetch-add! v 0 10))
  (assert-eq "val is now 16" 16 (vector-ref v 0))
  (assert-eq "fetch-add -4 (3 args)" 16 (atomic-fetch-add! v 0 -4))
  (assert-eq "val is now 12" 12 (vector-ref v 0)))

(let ((bv (make-bytevector 16 0)))
  (atomic-store! bv 0 100)
  (assert-eq "bv fetch-add 25" 100 (atomic-fetch-add! bv 0 25))
  (assert-eq "bv is now 125" 125 (atomic-load bv 0)))

;; 5. Atomic Compare-and-Swap (atomic-cas!)
(display "=== 5. Testing atomic-cas! ===\n")
(let ((v (vector 10)))
  ;; Successful CAS with 3 args (implicit offset 0)
  (assert-eq "cas matched old value 10" 10 (atomic-cas! v 10 20))
  (assert-eq "val updated to 20" 20 (vector-ref v 0))
  ;; Failed CAS
  (assert-eq "cas failed to match 999" 20 (atomic-cas! v 999 50))
  (assert-eq "val remains 20" 20 (vector-ref v 0))
  ;; Successful CAS with 4 args (explicit offset 0)
  (assert-eq "cas matched with 4 args" 20 (atomic-cas! v 0 20 77))
  (assert-eq "val updated to 77" 77 (vector-ref v 0))
  ;; CAS on booleans
  (atomic-store! v 0 #f)
  (assert-eq "cas boolean match #f" #f (atomic-cas! v 0 #f #t))
  (assert-eq "val updated to #t" #t (vector-ref v 0)))

;; 6. Atomic operations on raw memory addresses
(display "=== 6. Testing atomics on raw memory addresses ===\n")
(let* ((bv (make-bytevector 16 0))
       (raw-addr (%object-address bv)))
  (atomic-store! raw-addr 555)
  (assert-eq "raw-addr load" 555 (atomic-load raw-addr))
  (assert-eq "raw-addr fetch-add 111" 555 (atomic-fetch-add! raw-addr 111))
  (assert-eq "raw-addr load after add" 666 (atomic-load raw-addr))
  (assert-eq "raw-addr cas 666 -> 888" 666 (atomic-cas! raw-addr 666 888))
  (assert-eq "raw-addr load after cas" 888 (atomic-load raw-addr))
  (assert-eq "bytevector view matches raw store" 888 (atomic-load bv 0)))

;; 7. Pure Scheme Spinlock using atomic-cas! and cpu-pause!
(display "=== 7. Testing Pure Scheme Spinlock ===\n")
(define (make-spinlock)
  (vector 0))

(define (spinlock-acquire! lock)
  (let loop ()
    (if (= (atomic-cas! lock 0 0 1) 0)
        #t
        (begin
          (cpu-pause!)
          (loop)))))

(define (spinlock-release! lock)
  (cpu-mfence!)
  (atomic-store! lock 0 0))

(let ((lock (make-spinlock)))
  (spinlock-acquire! lock)
  (assert-eq "spinlock held" 1 (vector-ref lock 0))
  (spinlock-release! lock)
  (assert-eq "spinlock released" 0 (vector-ref lock 0)))

;; 8. Multi-threaded Contention Test
(display "=== 8. Multi-threaded Atomic Contention Test ===\n")
(let* ((shared-counter (vector 0))
       (shared-lock (make-spinlock))
       (num-threads 4)
       (iters 5000)
       (threads '()))
  ;; Test lock-free atomic-fetch-add! under multi-threaded contention
  (let loop ((i 0))
    (if (< i num-threads)
        (let ((t (sys-thread-make
                  (lambda ()
                    (let thread-loop ((j 0))
                      (when (< j iters)
                        (atomic-fetch-add! shared-counter 1)
                        (thread-loop (+ j 1))))))))
          (sys-thread-start! t)
          (set! threads (cons t threads))
          (loop (+ i 1)))))

  (for-each (lambda (t) (sys-thread-join! t)) threads)
  (assert-eq "concurrent atomic-fetch-add! total matches expected"
             (* num-threads iters)
             (vector-ref shared-counter 0))

  ;; Test pure Scheme spinlock under multi-threaded contention
  (set! threads '())
  (vector-set! shared-counter 0 0)
  (let loop ((i 0))
    (if (< i num-threads)
        (let ((t (sys-thread-make
                  (lambda ()
                    (let thread-loop ((j 0))
                      (when (< j iters)
                        (spinlock-acquire! shared-lock)
                        (let ((cur (vector-ref shared-counter 0)))
                          (vector-set! shared-counter 0 (+ cur 1)))
                        (spinlock-release! shared-lock)
                        (thread-loop (+ j 1))))))))
          (sys-thread-start! t)
          (set! threads (cons t threads))
          (loop (+ i 1)))))

  (for-each (lambda (t) (sys-thread-join! t)) threads)
  (assert-eq "pure Scheme spinlock protected counter matches expected"
             (* num-threads iters)
             (vector-ref shared-counter 0)))

(display "ALL ATOMIC & HARDWARE CONCURRENCY TESTS PASSED!\n")

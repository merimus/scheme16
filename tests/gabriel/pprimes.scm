(import (scheme base) (scheme thread) (scheme write))

(define (string->integer str)
  (let ((len (string-length str)))
    (let loop ((i 0) (acc 0))
      (if (= i len)
          acc
          (loop (+ i 1) (+ (* acc 10) (- (char->integer (string-ref str i)) 48)))))))

;; Simple primality test
(define (prime? n)
  (cond
    ((<= n 1) #f)
    ((= n 2) #t)
    ((= (remainder n 2) 0) #f)
    (else
     (let loop ((i 3))
       (if (<= (* i i) n)
           (if (= (remainder n i) 0)
               #f
               (loop (+ i 2)))
           #t)))))

(define (pprimes threads-count limit)
  (let ((m (make-mutex))
        (next-num 2)
        (chunk-size 1000)
        (results (make-vector threads-count 0)))

    (define (worker idx)
      (lambda ()
        (let loop ((primes-count 0))
          (mutex-lock! m)
          (let ((start next-num))
            (set! next-num (+ next-num chunk-size))
            (mutex-unlock! m)
            
            (if (< start limit)
                (let ((end (if (< (+ start chunk-size) limit) (+ start chunk-size) limit)))
                  (let loop-chunk ((curr start) (c primes-count))
                    (if (< curr end)
                        (if (prime? curr)
                            (loop-chunk (+ curr 1) (+ c 1))
                            (loop-chunk (+ curr 1) c))
                        (loop c))))
                (vector-set! results idx primes-count))))))

    ;; Spawn threads
    (let loop-spawn ((i 0) (acc '()))
      (if (< i threads-count)
          (let ((t (make-thread (worker i))))
            (thread-start! t)
            (loop-spawn (+ i 1) (cons t acc)))
          
          ;; Wait and gather results
          (begin
            (let loop-join ((ts acc))
              (if (not (null? ts))
                  (begin
                    (thread-join! (car ts))
                    (loop-join (cdr ts)))))
            
            ;; Sum counts
            (let loop-sum ((i 0) (total-primes 0))
              (if (< i threads-count)
                  (loop-sum (+ i 1) (+ total-primes (vector-ref results i)))
                  total-primes)))))))

(let ((args (command-line)))
  (let ((t-count (if (>= (length args) 2) (string->integer (cadr args)) 4))
        (limit (if (>= (length args) 3) (string->integer (caddr args)) 200000)))
    (display "Checking primes up to ") (write limit) (display " using ") (write t-count) (display " threads...\n")
    (let ((count (pprimes t-count limit)))
      (display "Total primes found: ") (write count) (newline))))

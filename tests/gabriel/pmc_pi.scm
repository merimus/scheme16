(import (scheme base) (scheme thread) (scheme write))

;; Simple Linear Congruential Generator (LCG)
(define (lcg-next seed)
  (remainder (+ (* seed 1103515245) 12345) 2147483648))

(define (string->integer str)
  (let ((len (string-length str)))
    (let loop ((i 0) (acc 0))
      (if (= i len)
          acc
          (loop (+ i 1) (+ (* acc 10) (- (char->integer (string-ref str i)) 48)))))))

(define (pmc-pi threads-count total-samples)
  (let ((samples-per-thread (quotient total-samples threads-count))
        (results (make-vector threads-count 0))
        (threads '()))
    
    (define (make-worker idx)
      (lambda ()
        (let ((seed (+ 12345 (* idx 999))))
          (let loop ((i 0) (hits 0) (curr-seed seed))
            (if (< i samples-per-thread)
                (let* ((next-seed1 (lcg-next curr-seed))
                       (x-raw (remainder next-seed1 10000))
                       (next-seed2 (lcg-next next-seed1))
                       (y-raw (remainder next-seed2 10000)))
                  (let ((dist (+ (* x-raw x-raw) (* y-raw y-raw))))
                    (if (<= dist 100000000)
                        (loop (+ i 1) (+ hits 1) next-seed2)
                        (loop (+ i 1) hits next-seed2))))
                (vector-set! results idx hits))))))

    ;; Spawn threads
    (let loop-spawn ((i 0) (acc '()))
      (if (< i threads-count)
          (let ((t (make-thread (make-worker i))))
            (thread-start! t)
            (loop-spawn (+ i 1) (cons t acc)))
          
          ;; Wait and gather results
          (begin
            (let loop-join ((ts acc))
              (if (not (null? ts))
                  (begin
                    (thread-join! (car ts))
                    (loop-join (cdr ts)))))
            
            ;; Sum all hits
            (let loop-sum ((i 0) (total-hits 0))
              (if (< i threads-count)
                  (loop-sum (+ i 1) (+ total-hits (vector-ref results i)))
                  (let ((pi-est (fl* 4.0 (fl/ (integer->flonum total-hits) (integer->flonum total-samples)))))
                    pi-est))))))))

(let ((args (command-line)))
  (let ((t-count (if (>= (length args) 2) (string->integer (cadr args)) 4))
        (s-count (if (>= (length args) 3) (string->integer (caddr args)) 10000000)))
    (display "Estimating PI using ") (write t-count) (display " threads, ") (write s-count) (display " samples...\n")
    (let ((res (pmc-pi t-count s-count)))
      (display "Estimated PI: ") (write res) (newline))))

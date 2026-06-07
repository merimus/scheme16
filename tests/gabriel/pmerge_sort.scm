(import (scheme base) (scheme thread) (scheme write))

;; Simple LCG
(define (lcg-next seed)
  (remainder (+ (* seed 1103515245) 12345) 2147483648))

(define (string->integer str)
  (let ((len (string-length str)))
    (let loop ((i 0) (acc 0))
      (if (= i len)
          acc
          (loop (+ i 1) (+ (* acc 10) (- (char->integer (string-ref str i)) 48)))))))

;; Sequential merge of vector slices src[start..mid] and src[mid..end] into dest[start..end]
(define (merge! src dest start mid end)
  (let loop ((i start) (j mid) (k start))
    (cond
      ((and (< i mid) (< j end))
       (if (< (vector-ref src i) (vector-ref src j))
           (begin
             (vector-set! dest k (vector-ref src i))
             (loop (+ i 1) j (+ k 1)))
           (begin
             (vector-set! dest k (vector-ref src j))
             (loop i (+ j 1) (+ k 1)))))
      ((< i mid)
       (vector-set! dest k (vector-ref src i))
       (loop (+ i 1) j (+ k 1)))
      ((< j end)
       (vector-set! dest k (vector-ref src j))
       (loop i (+ j 1) (+ k 1))))))

;; Sequential merge sort
(define (seq-sort! src dest start end)
  (if (< (- end start) 2)
      (if (= (- end start) 1)
          (vector-set! dest start (vector-ref src start))
          (void))
      (let ((mid (+ start (quotient (- end start) 2))))
        (seq-sort! dest src start mid)
        (seq-sort! dest src mid end)
        (merge! src dest start mid end))))

;; Parallel merge sort
(define (par-sort! src dest start end depth depth-limit)
  (if (or (>= depth depth-limit) (< (- end start) 1000))
      (seq-sort! src dest start end)
      (let ((mid (+ start (quotient (- end start) 2))))
        (let ((t (make-thread (lambda () 
                                (par-sort! dest src start mid (+ depth 1) depth-limit)))))
          (thread-start! t)
          (par-sort! dest src mid end (+ depth 1) depth-limit)
          (thread-join! t)
          (merge! src dest start mid end)))))

;; Verification
(define (verify-sorted vec)
  (let ((len (vector-length vec)))
    (let loop ((i 0))
      (if (< i (- len 1))
          (if (<= (vector-ref vec i) (vector-ref vec (+ i 1)))
              (loop (+ i 1))
              (error "Verification: FAILED" i (vector-ref vec i) (vector-ref vec (+ i 1))))
          #t))))

(let ((args (command-line)))
  (let ((t-count (if (>= (length args) 2) (string->integer (cadr args)) 4))
        (size (if (>= (length args) 3) (string->integer (caddr args)) 100000)))
    (letrec ((log2 (lambda (n) (if (<= n 1) 0 (+ 1 (log2 (quotient n 2)))))))
      (let ((depth-limit (log2 t-count)))
        (display "Sorting vector of size ") (write size) 
        (display " using ") (write t-count) (display " threads (depth limit: ") (write depth-limit) (display ")...\n")
        
        (let ((src (make-vector size 0))
              (dest (make-vector size 0)))
          (let loop-gen ((i 0) (seed 12345))
            (if (< i size)
                (let ((next-seed (lcg-next seed)))
                  (vector-set! src i (remainder next-seed 1000000))
                  (vector-set! dest i (remainder next-seed 1000000))
                  (loop-gen (+ i 1) next-seed))))
          
          (par-sort! src dest 0 size 0 depth-limit)
          
          (verify-sorted dest)
          (display "Verification: PASSED\n"))))))))

(import (scheme base)
        (scheme write)
        (scheme time)
        (srfi 143))

;; Dedicated GC Benchmark for Immix Mark-Region & Card Table Write Barrier
;; Tests three distinct GC stress regimes:
;; 1. Card Table Mutator & Minor GC Stress (5,000,000 mutations into Old Gen vector)
;; 2. Major GC Long-Lived Graph Stress (large persistent tree + repeated Major GCs)
;; 3. Fragmentation & Hole Recycling Stress (mixed-size object survival)

(define (elapsed-ms j0 j1)
  (exact (floor (* 1000.0 (/ (inexact (- j1 j0)) (inexact (jiffies-per-second)))))))

;; Regime 1: Mutator Write Barrier & Minor GC Stress
(define (run-card-table-stress)
  (let ((vec (make-vector 32768 #f)))
    ;; Promote vec to Old Generation
    (collect-garbage 'minor)
    (let ((j0 (current-jiffy)))
      (let loop ((i 0))
        (if (< i 5000000)
            (begin
              ;; Mutate old-gen vector slot with newly allocated nursery pair
              (vector-set! vec (fxand i 32767) (cons i i))
              (loop (+ i 1)))
            (let ((j1 (current-jiffy)))
              (display "Regime 1 (Card Table & Minor GC 5M mutations): ")
              (display (elapsed-ms j0 j1))
              (display " ms")
              (newline)))))))

;; Regime 2: Long-Lived Heap Graph + Major GC Pause Stress
(define (make-tree depth)
  (if (<= depth 0)
      (cons 1 2)
      (cons (make-tree (- depth 1))
            (make-tree (- depth 1)))))

(define (run-major-gc-stress)
  ;; Build a depth-19 binary tree (~524,287 pairs = ~16 MB live graph)
  (let ((tree (make-tree 19)))
    ;; Promote entire tree to Old Gen
    (collect-garbage 'major)
    (let ((j0 (current-jiffy)))
      (let loop ((k 0))
        (if (< k 15)
            (begin
              ;; Allocate some short-lived garbage then force a Major GC
              (let alloc-garbage ((j 0))
                (when (< j 10000)
                  (let ((tmp (cons j j)))
                    (alloc-garbage (+ j 1)))))
              (collect-garbage 'major)
              (loop (+ k 1)))
            (let ((j1 (current-jiffy)))
              ;; Keep tree live
              (when (pair? tree)
                (display "Regime 2 (15 Major GCs on 16MB live tree): ")
                (display (elapsed-ms j0 j1))
                (display " ms")
                (newline))))))))

;; Regime 3: Fragmentation & Mixed-Size Object Survival Stress
(define (run-fragmentation-stress)
  (let ((survivors (make-vector 4096 #f))
        (j0 (current-jiffy)))
    (let loop ((round 0))
      (if (< round 50)
          (begin
            (let inner ((i 0))
              (when (< i 4096)
                ;; Allocate mixed sizes: pairs, 4-element vectors, 16-element vectors
                (let ((obj (case (modulo i 3)
                             ((0) (cons round i))
                             ((1) (vector round i (+ round i) (* round i)))
                             ((2) (make-vector 16 round)))))
                  ;; Only every 2nd object survives (creates 50% hole fragmentation)
                  (when (even? i)
                    (vector-set! survivors i obj)))
                (inner (+ i 1))))
            (when (= (modulo round 10) 9)
              (collect-garbage 'major))
            (loop (+ round 1)))
          (let ((j1 (current-jiffy)))
            (when (vector? survivors)
              (display "Regime 3 (Fragmentation & Hole Recycling 50 rounds): ")
              (display (elapsed-ms j0 j1))
              (display " ms")
              (newline)))))))

(display "=== Starting GC Benchmark Suite ===")
(newline)
(run-card-table-stress)
(run-major-gc-stress)
(run-fragmentation-stress)
(display "=== GC Benchmark Suite Completed ===")
(newline)

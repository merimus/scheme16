(import (scheme base)
        (scheme write)
        (scheme16 primitives)
        (scheme16 gc mmap)
        (scheme16 gc immix)
        (scheme16 gc))

(define (assert-true label cond-val)
  (if cond-val
      (begin (display "  [OK] ") (display label) (newline))
      (begin (display "  [FAIL] ") (display label) (newline) (error "Assertion failed" label))))

(define (test-tagging-helpers)
  (display "=== 1. Testing Pointer Tagging & Decoding Helpers ===") (newline)
  ;; Fixnum tag is 0
  (assert-true "fixnum 42 is not heap ptr" (not (is-heap-ptr? 42)))
  (assert-true "fixnum 0 is not heap ptr" (not (is-heap-ptr? 0)))
  ;; Heap ptr has tag 1
  (let ((p (cons 10 20)))
    (assert-true "pair is heap ptr" (is-heap-ptr? p)))
  (let ((v (vector 1 2 3)))
    (assert-true "vector is heap ptr" (is-heap-ptr? v))))

(define (test-gc-lifecycle)
  (display "=== 2. Testing GC Initialization & Minor/Major Cycles ===") (newline)
  ;; Initialize GC with 1 MB mature space
  (gc-init! (* 1024 1024) (* 256 1024))
  (display "  GC initialized successfully.") (newline)

  ;; Allocate live pair and vector
  (let ((live-pair (cons 12345 67890))
        (live-vec (vector 111 222 333)))
    (assert-true "live-pair car matches before GC" (= (car live-pair) 12345))
    (assert-true "live-pair cdr matches before GC" (= (cdr live-pair) 67890))
    (assert-true "live-vec ref 1 matches before GC" (= (vector-ref live-vec 1) 222))

    ;; Trigger Minor GC
    (display "  Triggering Minor GC...") (newline)
    (gc-minor!)
    (display "  Minor GC completed.") (newline)

    ;; Verify values after Minor GC
    (assert-true "live-pair car intact after Minor GC" (= (car live-pair) 12345))
    (assert-true "live-pair cdr intact after Minor GC" (= (cdr live-pair) 67890))
    (assert-true "live-vec ref 0 intact after Minor GC" (= (vector-ref live-vec 0) 111))
    (assert-true "live-vec ref 1 intact after Minor GC" (= (vector-ref live-vec 1) 222))
    (assert-true "live-vec ref 2 intact after Minor GC" (= (vector-ref live-vec 2) 333))

    ;; Trigger Major GC
    (display "  Triggering Major GC...") (newline)
    (gc-major!)
    (display "  Major GC completed.") (newline)

    ;; Verify values after Major GC
    (assert-true "live-pair car intact after Major GC" (= (car live-pair) 12345))
    (assert-true "live-pair cdr intact after Major GC" (= (cdr live-pair) 67890))
    (assert-true "live-vec ref 1 intact after Major GC" (= (vector-ref live-vec 1) 222))

    ;; Trigger C entry points
    (display "  Triggering scheme_collect_garbage C export...") (newline)
    (scheme_collect_garbage)
    (assert-true "live-pair car intact after scheme_collect_garbage" (= (car live-pair) 12345))

    (display "  Triggering scheme_collect_garbage_custom C export...") (newline)
    (scheme_collect_garbage_custom 'major #f)
    (assert-true "live-pair car intact after scheme_collect_garbage_custom" (= (car live-pair) 12345))))

(define (main)
  (test-tagging-helpers)
  (test-gc-lifecycle)
  (display "All Pure Scheme GC Core Tests Passed Successfully!") (newline))

(main)

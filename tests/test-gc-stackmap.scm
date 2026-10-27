(import (scheme base)
        (scheme write)
        (scheme16 primitives)
        (scheme16 gc stackmap))

(define (assert-true label cond-val)
  (if cond-val
      (begin (display "  [OK] ") (display label) (newline))
      (begin (display "  [FAIL] ") (display label) (newline) (error "Assertion failed" label))))

(define (test-stackmap-table-and-lookup)
  (display "=== 1. Testing Stackmap Table Initialization and Lookup ===") (newline)
  (let ((sm-base (k-get-scheme-stackmaps)))
    (assert-true "k-get-scheme-stackmaps returned valid pointer" (not (ptr-null? sm-base)))
    (let ((count (ptr->fixnum (ptr-read-u64 sm-base 0))))
      (display "  Total stackmap entries in binary: ") (display count) (newline)
      (assert-true "stackmap count > 0" (> count 0))

      ;; Initialize Pure Scheme Stackmap Index
      (gc-init-stackmaps!)
      (display "  Pure Scheme stackmap index initialized.") (newline)

      ;; Pick first entry directly from scheme_stackmaps
      (let* ((first-entry (ptr+ sm-base 8))
             (first-lbl (stackmap-entry-label first-entry))
             (first-lc (stackmap-entry-local-count first-entry))
             (first-fs (stackmap-entry-frame-size first-entry))
             (first-ac (stackmap-entry-arg-count first-entry)))
        (assert-true "first-lbl is non-null" (not (ptr-null? first-lbl)))
        (display "  First stackmap local-count: ") (display first-lc)
        (display ", frame-size: ") (display first-fs)
        (display ", arg-count: ") (display first-ac) (newline)

        ;; Lookup via Pure Scheme binary search
        (let ((found-sm (stackmap-lookup first-lbl)))
          (assert-true "stackmap-lookup found first entry" (not (ptr-null? found-sm)))
          (assert-true "found entry label matches" (u64=? (stackmap-entry-label found-sm) first-lbl))
          (assert-true "found entry local-count matches" (= (stackmap-entry-local-count found-sm) first-lc))
          (assert-true "found entry frame-size matches" (= (stackmap-entry-frame-size found-sm) first-fs))
          (assert-true "found entry arg-count matches" (= (stackmap-entry-arg-count found-sm) first-ac)))

        ;; Lookup again to test cache hit
        (let ((cached-sm (stackmap-lookup first-lbl)))
          (assert-true "cached lookup returns valid entry" (not (ptr-null? cached-sm)))
          (assert-true "cached entry matches label" (u64=? (stackmap-entry-label cached-sm) first-lbl)))

        ;; If count > 10, test a middle entry
        (if (> count 10)
            (let* ((mid-entry (ptr+ sm-base (+ 8 (* 5 32))))
                   (mid-lbl (stackmap-entry-label mid-entry))
                   (mid-lc (stackmap-entry-local-count mid-entry))
                   (found-mid (stackmap-lookup mid-lbl)))
              (assert-true "stackmap-lookup found middle entry" (not (ptr-null? found-mid)))
              (assert-true "middle entry label matches" (u64=? (stackmap-entry-label found-mid) mid-lbl))
              (assert-true "middle entry local-count matches" (= (stackmap-entry-local-count found-mid) mid-lc))))

        ;; Test non-existent entry lookup
        (let ((bogus (stackmap-lookup (ptr+ (ptr-null) #x123456))))
          (assert-true "lookup for bogus address returns null" (ptr-null? bogus)))))))

(define (test-thread-and-roots)
  (display "=== 2. Testing Thread Descriptors and GC Roots Tracing ===") (newline)
  (let ((t (k-get-current-thread)))
    (assert-true "current thread descriptor is non-null" (not (ptr-null? t)))

    ;; Trace thread roots
    (let ((thread-roots-visited 0))
      (gc-trace-thread-roots! t (lambda (slot)
                                  (set! thread-roots-visited (+ thread-roots-visited 1))))
      (display "  Thread roots visited: ") (display thread-roots-visited) (newline)
      (assert-true "thread roots tracing completed without crash" (>= thread-roots-visited 0)))

    ;; Trace global roots
    (let ((global-roots-visited 0))
      (gc-trace-global-roots! (lambda (slot)
                                (set! global-roots-visited (+ global-roots-visited 1))))
      (display "  Global roots visited: ") (display global-roots-visited) (newline)
      (assert-true "global roots visited >= 0" (>= global-roots-visited 0)))))

(define (test-stack-chain-tracing)
  (display "=== 3. Testing Active Stack Frame Chain Tracing ===") (newline)
  (let* ((t (k-get-current-thread))
         (obj1 (cons 100 200))
         (obj2 (vector 1 2 3 4))
         (frame (k-get-caller-frame))
         (caller-rbp (ptr-read-u64 frame 0))
         (caller-ret (ptr-read-u64 frame 8))
         (visited-slots 0))
    (assert-true "caller-rbp is valid" (not (ptr-null? caller-rbp)))
    (assert-true "caller-ret is valid" (not (ptr-null? caller-ret)))

    (gc-trace-stack-chain! t caller-rbp caller-ret
                           (lambda (slot)
                             (set! visited-slots (+ visited-slots 1))))
    (display "  Total stack slots with heap pointers visited: ") (display visited-slots) (newline)
    (assert-true "visited at least 1 stack root slot" (> visited-slots 0))
    ;; Keep obj1 and obj2 live
    (assert-true "obj1 car is 100" (= (car obj1) 100))
    (assert-true "obj2 length is 4" (= (vector-length obj2) 4))))

(define (main)
  (test-stackmap-table-and-lookup)
  (test-thread-and-roots)
  (test-stack-chain-tracing)
  (display "All GC Stackmap Tests Passed Successfully!") (newline))

(main)

(import (scheme base)
        (scheme write)
        (scheme process-context))

(display "==================================================\n")
(display "Starting Dynamic GC Resizing E2E Test\n")
(display "==================================================\n")

;; A helper to allocate approximately 'n' words of live data.
;; We construct a list of pairs, which will be kept live.
(define (allocate-live-list n)
  (let loop ((i 0) (acc '()))
    (if (< i n)
        (loop (+ i 1) (cons i acc))
        acc)))

(display "Step 1: Allocating first large live object to trigger high promotion...\n")
(define live-holder-1 (allocate-live-list 400000)) ;; ~400k pairs = ~6.4MB of live data

(display "Triggering 1st Minor GC (should show >30% promotion)...\n")
(collect-garbage 'minor #t)

(display "Step 2: Allocating second large live object to trigger high promotion...\n")
(define live-holder-2 (allocate-live-list 400000))

(display "Triggering 2nd Minor GC (should trigger Nursery Doubling!)...\n")
(collect-garbage 'minor #t)

(display "Step 3: Allocating more live objects to fill up Old Generation...\n")
(define live-holder-3 (allocate-live-list 400000))
(collect-garbage 'minor #t)

(define live-holder-4 (allocate-live-list 400000))
(collect-garbage 'minor #t)

(define live-holder-5 (allocate-live-list 400000))
(collect-garbage 'minor #t)

(display "Triggering 1st Major GC with Old Gen > 50% fullness...\n")
(collect-garbage 'major #t)

(display "Triggering 2nd Major GC with Old Gen > 50% fullness (should trigger Old Gen Doubling!)...\n")
(collect-garbage 'major #t)

(display "==================================================\n")
(display "Dynamic GC Resizing E2E Test Completed Successfully!\n")
(display "==================================================\n")

(import (scheme base)
        (scheme write)
        (scheme16 primitives)
        (scheme16 gc immix))

(define (assert-true label cond-val)
  (if cond-val
      (begin (display "  [OK] ") (display label) (newline))
      (begin (display "  [FAIL] ") (display label) (newline) (error "Assertion failed" label))))

(define (test-immix-default-32k)
  (display "=== 1. Testing Default 32 KB Immix Block Configuration ===") (newline)
  (assert-true "block-size is 32768" (= (immix-block-size) 32768))
  (assert-true "line-size is 256" (= (immix-line-size) 256))
  (assert-true "lines-per-block is 128" (= (immix-lines-per-block) 128))

  ;; Init 1 MB (32 blocks)
  (immix-init! (* 1024 1024))
  (assert-true "space-start is valid" (not (ptr-null? (immix-space-start))))
  (assert-true "block-count is 32" (= (immix-block-count) 32))
  (assert-true "all blocks initially FREE" (= (immix-block-state 0) IMMIX-BLOCK-FREE))

  ;; 1. Small allocation (64 bytes)
  (let ((obj1 (immix-alloc 64)))
    (assert-true "obj1 is non-null" (not (ptr-null? obj1)))
    (assert-true "block 0 transitioned from FREE to FULL" (= (immix-block-state 0) IMMIX-BLOCK-FULL))
    ;; Write & read check
    (ptr-write-u64! obj1 0 #x0112233445566778)
    (assert-true "obj1 data matches" (u64=? (ptr-read-u64 obj1 0) #x0112233445566778)))

  ;; 2. Allocate across multiple lines in block 0
  (let ((obj2 (immix-alloc 500)))
    (assert-true "obj2 is non-null" (not (ptr-null? obj2)))
    (ptr-write-u64! obj2 0 #x0cafebebecafebec)
    (assert-true "obj2 data matches" (u64=? (ptr-read-u64 obj2 0) #x0cafebebecafebec)))

  ;; 3. Large allocation (> 32 KB, e.g. 70 KB = 3 blocks)
  (let ((large-obj (immix-alloc (* 70 1024))))
    (assert-true "large-obj allocated" (not (ptr-null? large-obj)))
    (ptr-write-u64! large-obj 0 #x01a2b3c4d5e6f708)
    (assert-true "large-obj data matches" (u64=? (ptr-read-u64 large-obj 0) #x01a2b3c4d5e6f708)))

  ;; 4. Test Marking & Sweeping
  ;; Reset local TLAB so next allocation claims a new block
  (immix-reset-local-tlab!)
  ;; Allocate objA in block 4
  (let* ((objA (immix-alloc 100))
         (objB (immix-alloc 200)))
    ;; Mark only objA as live, objB will die
    (immix-mark-lines! objA 100)
    ;; Run Immix Sweeper
    (immix-sweep!)
    (display "  Immix sweep completed.") (newline)
    ;; Verify that block 0 (where obj1/obj2 were unmarked) transitioned to FREE
    (assert-true "unmarked block 0 transitioned to FREE" (= (immix-block-state 0) IMMIX-BLOCK-FREE))
    (assert-true "partially marked block 4 transitioned to RECYCLABLE" (= (immix-block-state 4) IMMIX-BLOCK-RECYCLABLE)))

  (immix-destroy!)
  (assert-true "immix-destroy! freed heap" (ptr-null? (immix-space-start))))

(define (test-immix-configurable-4k-sagos)
  (display "=== 2. Testing Configurable 4 KB Block Size (SAGOS Kernel Mode) ===") (newline)
  ;; Configure for 4 KB blocks (shift 12), 256 B lines (shift 8) -> 16 lines/block
  (immix-configure! 12 8)
  (assert-true "block-size is 4096" (= (immix-block-size) 4096))
  (assert-true "line-size is 256" (= (immix-line-size) 256))
  (assert-true "lines-per-block is 16" (= (immix-lines-per-block) 16))

  ;; Init 64 KB (16 blocks of 4KB each)
  (immix-init! (* 64 1024))
  (assert-true "block-count is 16" (= (immix-block-count) 16))

  ;; Allocate two objects
  (let ((kobj1 (immix-alloc 128))
        (kobj2 (immix-alloc 256)))
    (assert-true "kobj1 allocated in 4KB mode" (not (ptr-null? kobj1)))
    (assert-true "kobj2 allocated in 4KB mode" (not (ptr-null? kobj2)))
    (ptr-write-u64! kobj1 0 #x04b10c4001002003)
    (assert-true "kobj1 data verified" (u64=? (ptr-read-u64 kobj1 0) #x04b10c4001002003))

    ;; Mark kobj1 live and sweep
    (immix-mark-lines! kobj1 128)
    (immix-sweep!)
    ;; Verify partially occupied block is RECYCLABLE
    (assert-true "block with surviving kobj1 is RECYCLABLE" (= (immix-block-state 0) IMMIX-BLOCK-RECYCLABLE))

    ;; Allocate again: should reuse hole in RECYCLABLE block 0!
    (let ((kobj3 (immix-alloc 128)))
      (assert-true "kobj3 allocated into recyclable hole" (not (ptr-null? kobj3)))
      (ptr-write-u64! kobj3 0 #x04b10c4f11122334)
      (assert-true "kobj3 data verified" (u64=? (ptr-read-u64 kobj3 0) #x04b10c4f11122334))))

  (immix-destroy!)
  (assert-true "4KB Immix space cleanly destroyed" (ptr-null? (immix-space-start))))

(define (main)
  (test-immix-default-32k)
  (test-immix-configurable-4k-sagos)
  (display "All Immix Allocator & Sweeper Tests Passed Successfully!") (newline))

(main)

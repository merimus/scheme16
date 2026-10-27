(import (scheme base)
        (scheme write)
        (scheme16 primitives)
        (scheme16 gc mmap))

(define (assert-true label cond-val)
  (if cond-val
      (begin (display "  [OK] ") (display label) (newline))
      (begin (display "  [FAIL] ") (display label) (newline) (error "Assertion failed" label))))

(define (test-mmap-basic)
  (display "=== 1. Testing Basic mmap/munmap Allocation ===") (newline)
  (let* ((pages 4)
         (p (gc-alloc-pages pages)))
    (assert-true "p is valid and not null" (gc-page-valid? p))
    (assert-true "p is page-aligned (4096)" (= (remainder (ptr-diff p (ptr-null)) 4096) 0))

    ;; Write across all 4 allocated pages
    (ptr-write-u64! p 0 #x0122334455667788)
    (ptr-write-u64! p 4096 #x0deadbeefcafebab)
    (ptr-write-u64! p 8192 #x0102030405060708)
    (ptr-write-u64! p 12288 #x0aaaaaaa55555555)

    ;; Read back and verify
    (assert-true "page 0 value matches" (u64=? (ptr-read-u64 p 0) #x0122334455667788))
    (assert-true "page 1 value matches" (u64=? (ptr-read-u64 p 4096) #x0deadbeefcafebab))
    (assert-true "page 2 value matches" (u64=? (ptr-read-u64 p 8192) #x0102030405060708))
    (assert-true "page 3 value matches" (u64=? (ptr-read-u64 p 12288) #x0aaaaaaa55555555))

    ;; Free memory
    (let ((res (gc-free-pages p pages)))
      (assert-true "gc-free-pages returned 0 (success)" (= res 0)))))

(define (test-custom-provider)
  (display "=== 2. Testing Pluggable Page Provider Registration ===") (newline)
  (let* ((mock-alloc-called 0)
         (mock-free-called 0)
         (mock-ptr (ptr+ (ptr-null) #x100000)))
    (register-page-provider!
      (lambda (num-pages)
        (set! mock-alloc-called (+ mock-alloc-called 1))
        mock-ptr)
      (lambda (ptr num-pages)
        (set! mock-free-called (+ mock-free-called 1))
        0))

    (let ((allocated (gc-alloc-pages 2)))
      (assert-true "custom alloc hook was invoked" (= mock-alloc-called 1))
      (assert-true "custom alloc returned mock ptr" (ptr=? allocated mock-ptr)))

    (let ((freed (gc-free-pages mock-ptr 2)))
      (assert-true "custom free hook was invoked" (= mock-free-called 1))
      (assert-true "custom free returned 0" (= freed 0)))

    ;; Reset provider to default
    (register-page-provider! #f #f)
    (display "  [OK] Pluggable page provider successfully verified!") (newline)))

(define (main)
  (test-mmap-basic)
  (test-custom-provider)
  (display "=== All (scheme16 gc mmap) Tests Passed! ===") (newline))

(main)

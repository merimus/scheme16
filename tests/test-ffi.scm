(import (scheme base)
        (scheme write)
        (scheme16 foreign))

(define (assert-equal actual expected msg)
  (if (equal? actual expected)
      (begin
        (display "PASS: ")
        (display msg)
        (newline))
      (begin
        (display "FAIL: ")
        (display msg)
        (display " | expected: ")
        (write expected)
        (display " | actual: ")
        (write actual)
        (newline)
        (error "test-ffi failed" msg))))

(define (assert-true val msg)
  (assert-equal (if val #t #f) #t msg))

;; 1. Direct C Math & String Functions (libc & libm)
(define-foreign c-strlen (string) int "strlen")
(define-foreign c-strcmp (string string) int "strcmp")
(define-foreign c-hypot (double double) double "hypot")
(define-foreign c-cos (double) double "cos")

(display "=== Testing Path 2: Native C FFI & Systems Interop ===")
(newline)

(assert-equal (c-strlen "hello scheme16") 14 "libc strlen via define-foreign")
(assert-equal (c-strcmp "abc" "abc") 0 "libc strcmp equal strings")
(assert-true (< (c-strcmp "abc" "xyz") 0) "libc strcmp less than")
(assert-equal (c-hypot 3.0 4.0) 5.0 "libm hypot(3.0, 4.0) via SSE registers")
(assert-equal (c-hypot 5.0 12.0) 13.0 "libm hypot(5.0, 12.0) via SSE registers")
(assert-equal (c-cos 0.0) 1.0 "libm cos(0.0)")

;; 2. First-Class C Pointers (TYPE_C_POINTER) & Memory Management
(define raw-ptr (c-malloc 64))
(assert-true (c-pointer? raw-ptr) "c-pointer? predicate on c-malloc pointer")
(assert-equal (c-null? raw-ptr) #f "c-null? is false on allocated pointer")
(assert-equal (c-null? (c-null-pointer)) #t "c-null? is true on c-null-pointer")
(assert-equal (c-null? #f) #t "c-null? is true on #f")

(define raw-addr (c-pointer->address raw-ptr))
(assert-true (> raw-addr 0) "c-pointer->address returns positive address")
(assert-equal (c-pointer->address (address->c-pointer raw-addr)) raw-addr "address->c-pointer round-trip")

;; 3. Zero-Copy C Struct & Memory Accessors
(c-set-u8! raw-ptr 0 255)
(assert-equal (c-ref-u8 raw-ptr 0) 255 "c-set-u8! / c-ref-u8")

(c-set-s32! raw-ptr 4 -123456)
(assert-equal (c-ref-s32 raw-ptr 4) -123456 "c-set-s32! / c-ref-s32 negative 32-bit int")

(c-set-s64! raw-ptr 8 9876543210)
(assert-equal (c-ref-s64 raw-ptr 8) 9876543210 "c-set-s64! / c-ref-s64 64-bit int")

(c-set-f64! raw-ptr 16 3.1415926535)
(assert-equal (c-ref-f64 raw-ptr 16) 3.1415926535 "c-set-f64! / c-ref-f64 double float")

(define sub-ptr (c-calloc 4 8))
(c-set-pointer! raw-ptr 24 sub-ptr)
(assert-equal (c-pointer->address (c-ref-pointer raw-ptr 24))
              (c-pointer->address sub-ptr)
              "c-set-pointer! / c-ref-pointer nested pointer field")

(define cstr (string->c-string "Scheme16 FFI C-String"))
(assert-equal (c-string->string cstr) "Scheme16 FFI C-String" "string->c-string and c-string->string round-trip")
(c-free cstr)
(c-free sub-ptr)
(c-free raw-ptr)
(assert-equal (c-null? raw-ptr) #t "c-free zeroes C pointer cell")

;; 4. Pinned Bytevectors (Allocated in Non-Moving Immix Old Gen)
(define pinned-bv (make-pinned-bytevector 32 77))
(define pinned-addr-before (c-pointer->address (bytevector->c-pointer pinned-bv)))
(assert-equal (bytevector-u8-ref pinned-bv 0) 77 "make-pinned-bytevector initial fill")
(collect-garbage 'minor)
(collect-garbage 'major)
(define pinned-addr-after (c-pointer->address (bytevector->c-pointer pinned-bv)))
(assert-equal pinned-addr-after pinned-addr-before "make-pinned-bytevector address unchanged across Minor & Major GC")
(assert-equal (c-ref-u8 (bytevector->c-pointer pinned-bv) 15) 77 "C pointer direct read from pinned bytevector")

;; 5. Dynamic Linker (dlopen / dlsym)
(define main-lib (foreign-load-library #f))
(assert-true (c-pointer? main-lib) "foreign-load-library #f opens global symbol table")
(define dlsym-strlen (foreign-dlsym main-lib "strlen"))
(assert-true (and (c-pointer? dlsym-strlen) (not (c-null? dlsym-strlen))) "foreign-dlsym resolves libc strlen symbol")

;; 6. C-to-Scheme Callbacks (qsort with GC stress inside Scheme callback)
(define-foreign c-qsort (pointer int int pointer) void "qsort")

(define sort-buf (c-malloc 40)) ;; 10 x int32
(define initial-vals '(42 -7 100 3 0 -99 15 8 23 1))
(let loop ((vs initial-vals) (idx 0))
  (if (not (null? vs))
      (begin
        (c-set-s32! sort-buf (* idx 4) (car vs))
        (loop (cdr vs) (+ idx 1)))))

(define cmp-callback
  (make-c-callback
    (lambda (ptr-a ptr-b)
      ;; Allocate nursery objects on every comparison to stress GC during C callback
      (let ((garbage (list (vector 1 2 3 4) (string-append "cb" "-alloc")))
            (a (c-ref-s32 ptr-a 0))
            (b (c-ref-s32 ptr-b 0)))
        (if (pair? garbage)
            (cond
              ((< a b) -1)
              ((> a b) 1)
              (else 0))
            0)))
    '(pointer pointer)
    'int))

(c-qsort sort-buf 10 4 cmp-callback)

(define sorted-vals
  (let loop ((idx 0) (acc '()))
    (if (= idx 10)
        (reverse acc)
        (loop (+ idx 1) (cons (c-ref-s32 sort-buf (* idx 4)) acc)))))

(assert-equal sorted-vals '(-99 -7 0 1 3 8 15 23 42 100) "libc qsort with Scheme comparator callback under GC allocation stress")
(c-free sort-buf)

(display "=== ALL PATH 2 NATIVE C FFI & INTEROP TESTS PASSED! ===")
(newline)

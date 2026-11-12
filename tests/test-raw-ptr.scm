(import (scheme base)
        (scheme write))

;; Leaf Foreign Functions returning and taking raw-ptr / u64
(define-foreign-leaf get-kernel-base () raw-ptr "k_get_kernel_base")
(define-foreign-leaf get-phys-base () u64 "k_get_phys_base")
(define-foreign-leaf get-buffer-ptr () raw-ptr "k_get_buffer_ptr")
(define-foreign-leaf verify-buffer (raw-ptr uint64) bool "k_verify_buffer")
(define-foreign-leaf u64-echo (uint64) uint64 "k_u64_echo")

(define (assert-true name cond-val)
  (if cond-val
      (begin (display "PASS: ") (display name) (newline))
      (begin (display "FAIL: ") (display name) (newline) (error "assertion failed" name))))

(define (test-raw-ptr-ffi)
  (display "--- Testing Raw Pointer & U64 FFI ---\n")
  (let ((kbase (get-kernel-base))
        (pbase (get-phys-base)))
    ;; Check u64-echo preserves all 64 bits
    (let ((echoed-k (u64-echo kbase))
          (echoed-p (u64-echo pbase)))
      (assert-true "u64-echo preserves kbase" (u64=? kbase echoed-k))
      (assert-true "u64-echo preserves pbase" (u64=? pbase echoed-p)))
    ;; Unsigned comparison: kernel base (0xffffffff...) > phys base (0x100000000)
    (assert-true "kernel base > phys base" (ptr>? kbase pbase))
    (assert-true "phys base < kernel base" (ptr<? pbase kbase))
    (assert-true "kernel base >= phys base" (ptr>=? kbase pbase))
    (assert-true "phys base <= kernel base" (ptr<=? pbase kbase))))

(define (test-ptr-arithmetic)
  (display "--- Testing Pointer Arithmetic (ptr+, ptr-, ptr-diff) ---\n")
  (let* ((buf (get-buffer-ptr))
         (p1 (ptr+ buf 64))
         (p2 (ptr+ p1 128))
         (diff (ptr-diff p2 p1)))
    (assert-true "ptr-diff returns 128" (= diff 128))
    (assert-true "ptr- returns p1" (ptr=? (ptr- p2 128) p1))
    ;; Dynamic offset in ptr+ and ptr-
    (let* ((off 32)
           (p3 (ptr+ buf off))
           (p4 (ptr- p3 off)))
      (assert-true "ptr+ dynamic offset" (ptr=? p4 buf)))))

(define (test-u64-arithmetic)
  (display "--- Testing 64-Bit Machine Word Arithmetic ---\n")
  (let ((a (fixnum->ptr #x100000000))
        (b (fixnum->ptr #x200000000)))
    (assert-true "u64+" (u64=? (u64+ a b) #x300000000))
    (assert-true "u64-" (u64=? (u64- b a) #x100000000))
    (assert-true "u64*" (u64=? (u64* a 2) #x200000000))
    (assert-true "u64-and" (u64=? (u64-and (fixnum->ptr #xff00) (fixnum->ptr #x0ff0)) #x0f00))
    (assert-true "u64-or"  (u64=? (u64-or  (fixnum->ptr #xff00) (fixnum->ptr #x00ff)) #xffff))
    (assert-true "u64-xor" (u64=? (u64-xor (fixnum->ptr #xffff) (fixnum->ptr #x00ff)) #xff00))
    (assert-true "u64-not + 1 = 0" (u64=? (u64+ (u64-not (fixnum->ptr 0)) 1) 0))
    (assert-true "u64-shift-left" (u64=? (u64-shift-left (fixnum->ptr 1) 32) #x100000000))
    (assert-true "u64-shift-right" (u64=? (u64-shift-right a 32) 1))))

(define (test-memory-read-write)
  (display "--- Testing ptr-read-* and ptr-write-* ---\n")
  (let ((buf (get-buffer-ptr)))
    ;; 1. ptr-write-u64! with 2 args (offset 0)
    (ptr-write-u64! buf #x0123456789abcdef)
    (assert-true "ptr-read-u64 offset 0" (u64=? (ptr-read-u64 buf) #x0123456789abcdef))
    (assert-true "verify-buffer helper" (verify-buffer buf #x0123456789abcdef))

    ;; 2. ptr-write-u64! with 3 args (immediate offset 8)
    (ptr-write-u64! buf 8 #x0fedcba987654321)
    (assert-true "ptr-read-u64 offset 8" (u64=? (ptr-read-u64 buf 8) #x0fedcba987654321))

    ;; 3. ptr-write-u64! with dynamic offset and high bit 63 set (from kernel base)
    (let ((off 16)
          (kbase (get-kernel-base)))
      (ptr-write-u64! buf off kbase)
      (assert-true "ptr-read-u64 dynamic offset" (u64=? (ptr-read-u64 buf off) kbase)))

    ;; 4. ptr-read-u8 / ptr-write-u8!
    (ptr-write-u8! buf 32 127)
    (assert-true "ptr-read-u8 imm" (= (ptr-read-u8 buf 32) 127))
    (let ((off 33))
      (ptr-write-u8! buf off 255)
      (assert-true "ptr-read-u8 dynamic" (= (ptr-read-u8 buf off) 255)))

    ;; 5. ptr-read-u32 / ptr-write-u32!
    (ptr-write-u32! buf 40 #x12345678)
    (assert-true "ptr-read-u32 imm" (= (ptr-read-u32 buf 40) #x12345678))
    (let ((off 44))
      (ptr-write-u32! buf off #x87654321)
      (assert-true "ptr-read-u32 dynamic" (= (ptr-read-u32 buf off) #x87654321)))

    ;; 5b. Unaligned raw-ptr (4 mod 8 and 2 mod 8) must NOT be treated as heap tag
    (let ((p4 (ptr+ buf 4))
          (p2 (ptr+ buf 2)))
      (ptr-write-u32! p4 0 #x11223344)
      (assert-true "ptr-read-u32 on 4-mod-8 raw-ptr" (= (ptr-read-u32 p4 0) #x11223344))
      (ptr-write-u32! p4 4 #x55667788)
      (assert-true "ptr-read-u32 on 4-mod-8 raw-ptr + 4" (= (ptr-read-u32 p4 4) #x55667788))
      (ptr-write-u8! p2 0 #xa5)
      (assert-true "ptr-read-u8 on 2-mod-8 raw-ptr" (= (ptr-read-u8 p2 0) #xa5)))

    ;; 6. bytevector compatibility
    (let ((bv (make-bytevector 32 0)))
      (ptr-write-u64! bv 0 #x0123456789abcdef)
      (assert-true "ptr-read-u64 on bytevector" (u64=? (ptr-read-u64 bv) #x0123456789abcdef))
      (assert-true "c-pointer->raw-ptr on bytevector" (not (ptr-null? (c-pointer->raw-ptr bv)))))))

(define (test-null-and-tags)
  (display "--- Testing Null & Tag Operations ---\n")
  (assert-true "ptr-null is null" (ptr-null? (ptr-null)))
  (assert-true "ptr-null equals 0" (u64=? (ptr-null) 0))
  (assert-true "non-zero is not null" (not (ptr-null? (get-kernel-base))))
  (let* ((fx 12345)
         (p (fixnum->ptr fx))
         (fx2 (ptr->fixnum p)))
    (assert-true "fixnum->ptr and ptr->fixnum roundtrip" (= fx fx2))
    (assert-true "fixnum->ptr value equals fx" (u64=? p 12345))))

(define (test-gc-safety)
  (display "--- Testing GC Safety with Raw Pointers Across Allocations ---\n")
  ;; Hold raw-ptr values in local variables while triggering multiple nursery GCs.
  ;; If raw-ptr variables were scanned by GC as pointers, collector would crash dereferencing
  ;; 0xffffffff80001000 or 0x100000000.
  (let ((kbase (get-kernel-base))
        (pbase (get-phys-base))
        (buf (get-buffer-ptr)))
    (let loop ((i 0))
      (if (< i 50000)
          (begin
            ;; Allocate heap objects to trigger GCs
            (cons i (cons (make-bytevector 128 0) '()))
            (loop (+ i 1)))
          #f))
    ;; Verify raw pointer values are completely unchanged after nursery GCs
    (assert-true "kbase intact after GC" (u64=? kbase (get-kernel-base)))
    (assert-true "pbase intact after GC" (u64=? pbase (get-phys-base)))
    (assert-true "buf intact after GC" (u64=? buf (get-buffer-ptr)))))

(define (main)
  (test-raw-ptr-ffi)
  (test-ptr-arithmetic)
  (test-u64-arithmetic)
  (test-memory-read-write)
  (test-null-and-tags)
  (test-gc-safety)
  (display "=== All Raw Pointer & U64 Tests Passed Successfully! ===\n"))

(main)

(define-library (scheme16 constants)
  (export
    ;; Fixnum limits and bit properties
    fixnum-width
    fixnum-shift
    fixnum-tag
    fixnum-mask
    fixnum-min
    fixnum-max
    fixnum-min-immediate-string
    imm32-fixnum-min
    imm32-fixnum-max

    ;; Immediate values
    val-false
    val-true
    val-nil
    val-void
    val-eof

    ;; Heap pointer tag and mask
    heap-ptr-tag
    heap-ptr-mask
    char-tag
    char-mask
    immediate-tag-mask
    symbol-tag

    ;; Heap object type tags
    heap-type-pair
    heap-type-closure
    heap-type-string
    heap-type-continuation
    heap-type-vector
    heap-type-bytevector
    heap-type-flonum
    heap-type-port
    heap-type-rational
    heap-type-complex
    heap-type-thread
    heap-type-mutex
    heap-type-condvar
    heap-type-bignum
    heap-type-downward-continuation

    ;; Header manipulation and encoding
    heap-type-shift
    heap-type-mask
    record-asid-shift
    record-asid-multiplier
    make-heap-header
    header-pair
    header-flonum

    ;; Pair field offsets (relative to tagged pointer)
    pair-car-offset
    pair-cdr-offset
    payload-offset-to-header

    ;; POSIX file & I/O constants
    open-rdonly
    open-wronly
    open-creat
    open-trunc
    open-output-flags
    file-mode-rw-all

    ;; Linux x86-64 System Call Numbers (for reference / low-level emitters)
    sys-read-nr
    sys-write-nr
    sys-open-nr
    sys-close-nr
    sys-exit-nr

    ;; Thread descriptor offsets (shared with runtime/runtime.h via tools/gen_offsets.c)
    thread-offset-nursery-start
    thread-offset-nursery-end
    thread-offset-remembered-set-count-ptr
    thread-offset-last-scheme-rbp
    thread-offset-remembered-set-base
    thread-offset-saved-rbx
    thread-offset-saved-r12
    thread-offset-saved-r13
    thread-offset-blocking-c-call-return-address
    thread-offset-nursery-free
    thread-offset-nursery-end-effective
    thread-offset-c-saved-rbx
    thread-offset-c-saved-r12
    thread-offset-c-saved-r13
    thread-offset-ffi-saved-rbp
    thread-offset-ffi-saved-ret-addr
    thread-offset-ffi-saved-rbx
    thread-offset-ffi-saved-r12
    thread-offset-ffi-saved-r13
    thread-offset-ffi-depth
    thread-offset-ffi-entry-bottom-rbp
  )
  (import (scheme base)
          (scheme16 thread-offsets))
  (begin
    ;; Fixnum representations (61-bit signed integers on x86-64)
    (define fixnum-width 61)
    (define fixnum-shift 3)
    (define fixnum-tag 0)
    (define fixnum-mask 7)
    (define fixnum-min -1152921504606846976) ;; -2^60
    (define fixnum-max 1152921504606846975)  ;; 2^60 - 1
    (define fixnum-min-immediate-string "-9223372036854775808") ;; (-2^60) * 8 = -2^63
    (define imm32-fixnum-min -268435456)      ;; -2^28
    (define imm32-fixnum-max 268435455)       ;; 2^28 - 1

    ;; Scheme immediate values
    (define val-false 47)  ;; 0x2F: #f
    (define val-true  111) ;; 0x6F: #t
    (define val-nil   19)  ;; 0x13: '()
    (define val-void  79)  ;; 0x4F: #<void>
    (define val-eof   63)  ;; 0x3F: #<eof>

    ;; Heap pointer tagging
    (define heap-ptr-tag 1)
    (define heap-ptr-mask 7)
    (define char-tag 2)
    (define char-mask 7)
    (define immediate-tag-mask 255) ;; 0xFF
    (define symbol-tag 31)          ;; 0x1F

    ;; Heap object type tags (matching runtime/runtime.h)
    (define heap-type-pair 0)
    (define heap-type-closure 1)
    (define heap-type-string 2)
    (define heap-type-continuation 3)
    (define heap-type-vector 4)
    (define heap-type-bytevector 5)
    (define heap-type-flonum 6)
    (define heap-type-port 7)
    (define heap-type-rational 8)
    (define heap-type-complex 9)
    (define heap-type-thread 10)
    (define heap-type-mutex 11)
    (define heap-type-condvar 12)
    (define heap-type-bignum 13)
    (define heap-type-downward-continuation 14)

    ;; Header manipulation and encoding
    (define heap-type-shift 4)
    (define heap-type-mask 15)
    (define record-asid-shift 36)
    (define record-asid-multiplier 68719476736) ;; 2^36

    (define (make-heap-header size-bytes type-tag)
      (+ (* size-bytes 16) type-tag))

    (define header-pair (make-heap-header 16 heap-type-pair))   ;; 256
    (define header-flonum (make-heap-header 8 heap-type-flonum)) ;; 134

    ;; Pair field offsets relative to tagged heap pointer (address - heap-ptr-tag)
    (define pair-car-offset (- 0 heap-ptr-tag)) ;; -1
    (define pair-cdr-offset (- 8 heap-ptr-tag)) ;; 7
    (define payload-offset-to-header (- 0 (+ 8 heap-ptr-tag))) ;; -9

    ;; POSIX file & I/O constants
    (define open-rdonly 0)
    (define open-wronly 1)
    (define open-creat  64)
    (define open-trunc  512)
    (define open-output-flags (+ open-wronly open-creat open-trunc)) ;; 577
    (define file-mode-rw-all 438) ;; 0666 octal

    ;; Linux x86-64 System Call Numbers (for reference / low-level emitters)
    (define sys-read-nr 0)
    (define sys-write-nr 1)
    (define thread-offset-ffi-saved-rbx (+ thread-offset-ffi-saved-ret-addr 128))
    (define thread-offset-ffi-saved-r12 (+ thread-offset-ffi-saved-ret-addr 256))
    (define thread-offset-ffi-saved-r13 (+ thread-offset-ffi-saved-ret-addr 384))
    (define sys-open-nr 2)
    (define sys-close-nr 3)
    (define sys-exit-nr 60)
  ))

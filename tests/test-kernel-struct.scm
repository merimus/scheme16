;;; Test Scheme16 Kernel Struct DSL and Layout Sharing

(import (scheme base)
        (scheme write)
        (scheme process-context)
        (scheme16 foreign)
        (scheme16 kernel-struct))

(define failed 0)

(define-syntax assert-equal
  (syntax-rules ()
    ((assert-equal expr expected msg)
     (let ((actual expr)
           (exp expected))
       (if (equal? actual exp)
           (begin
             (display "  [OK] ")
             (display msg)
             (newline))
           (begin
             (display "  [FAIL] ")
             (display msg)
             (display " - expected: ")
             (write exp)
             (display ", got: ")
             (write actual)
             (newline)
             (set! failed (+ failed 1))))))))

(define-syntax assert-true
  (syntax-rules ()
    ((assert-true expr msg)
     (assert-equal (if expr #t #f) #t msg))))

;; 1. Define kernel struct: Process Control Block (PCB)
(define-kernel-struct pcb
  (pid u64)
  (state u32)
  (flags u32)
  (cr3 u64)
  (kstack raw-ptr)
  (name (bytes 16)))

(display "=== 1. Kernel Struct Offsets and Sizes ===\n")
(assert-equal pcb-pid-offset 0 "pcb-pid-offset == 0")
(assert-equal pcb-state-offset 8 "pcb-state-offset == 8")
(assert-equal pcb-flags-offset 12 "pcb-flags-offset == 12")
(assert-equal pcb-cr3-offset 16 "pcb-cr3-offset == 16")
(assert-equal pcb-kstack-offset 24 "pcb-kstack-offset == 24")
(assert-equal pcb-name-offset 32 "pcb-name-offset == 32")
(assert-equal pcb-size 48 "pcb-size == 48")
(assert-equal pcb-alignment 8 "pcb-alignment == 8")

(display "=== 2. Memory Read / Write via Typed Accessors & Setters ===\n")
(let* ((buf (make-pinned-bytevector pcb-size 0))
       (c-ptr (bytevector->c-pointer buf))
       (ptr (c-pointer->raw-ptr c-ptr)))
  ;; Write fields using setters
  (pcb-set-pid! ptr 42001)
  (pcb-set-state! ptr 3)
  (pcb-set-flags! ptr 7)
  (pcb-set-cr3! ptr (u64+ 0x100000000 0x4000))
  (pcb-set-kstack! ptr (ptr+ ptr 4096))

  ;; Verify fields using getters
  (assert-true (u64=? (pcb-pid ptr) 42001) "pcb-pid reads 42001")
  (assert-equal (pcb-state ptr) 3 "pcb-state reads 3")
  (assert-equal (pcb-flags ptr) 7 "pcb-flags reads 7")
  (assert-true (u64=? (pcb-cr3 ptr) (u64+ 0x100000000 0x4000)) "pcb-cr3 reads 0x100004000")
  (assert-true (ptr=? (pcb-kstack ptr) (ptr+ ptr 4096)) "pcb-kstack reads ptr + 4096")

  ;; Field pointer calculation
  (assert-true (ptr=? (pcb-cr3-ptr ptr) (ptr+ ptr 16)) "pcb-cr3-ptr returns ptr + 16")
  (assert-true (ptr=? (pcb-name-ptr ptr) (ptr+ ptr 32)) "pcb-name-ptr returns ptr + 32")

  ;; Array / byte buffer field manipulation
  (let ((name-ptr (pcb-name-ptr ptr)))
    (ptr-write-u8! name-ptr 0 83)  ;; 'S'
    (ptr-write-u8! name-ptr 1 65)  ;; 'A'
    (ptr-write-u8! name-ptr 2 71)  ;; 'G'
    (ptr-write-u8! name-ptr 3 79)  ;; 'O'
    (ptr-write-u8! name-ptr 4 83)  ;; 'S'
    (ptr-write-u8! name-ptr 5 0)   ;; '\0'
    (assert-equal (ptr-read-u8 name-ptr 0) 83 "name[0] == 'S'")
    (assert-equal (ptr-read-u8 name-ptr 1) 65 "name[1] == 'A'")
    (assert-equal (ptr-read-u8 name-ptr 2) 71 "name[2] == 'G'")
    (assert-equal (ptr-read-u8 name-ptr 3) 79 "name[3] == 'O'")
    (assert-equal (ptr-read-u8 name-ptr 4) 83 "name[4] == 'S'")
    (assert-equal (ptr-read-u8 name-ptr 5) 0 "name[5] == 0")))

(display "=== 2b. Packed, Signed, and Typed Array Structs ===\n")
(define-kernel-struct packed-pkt
  (packed)
  (tag u8)
  (delta i32)
  (sign-b i8)
  (words (array u32 4)))

(assert-equal packed-pkt-tag-offset 0 "packed tag offset == 0")
(assert-equal packed-pkt-delta-offset 1 "packed delta offset == 1 (unaligned)")
(assert-equal packed-pkt-sign-b-offset 5 "packed sign-b offset == 5")
(assert-equal packed-pkt-words-offset 6 "packed words offset == 6")
(assert-equal packed-pkt-size 22 "packed size == 22")
(assert-equal packed-pkt-alignment 1 "packed alignment == 1")

(let* ((pbuf (make-pinned-bytevector packed-pkt-size 0))
       (pptr (object->raw-ptr pbuf)))
  (packed-pkt-set-tag! pptr 200)
  (packed-pkt-set-delta! pptr -123456)
  (packed-pkt-set-sign-b! pptr -42)
  (packed-pkt-words-set! pptr 0 #x11223344)
  (packed-pkt-words-set! pptr 3 #xdeadbeef)
  (assert-equal (packed-pkt-tag pptr) 200 "packed u8 reads 200")
  (assert-equal (packed-pkt-delta pptr) -123456 "packed i32 reads -123456")
  (assert-equal (packed-pkt-sign-b pptr) -42 "packed i8 reads -42")
  (assert-equal (packed-pkt-words-ref pptr 0) #x11223344 "packed array ref[0]")
  (assert-equal (packed-pkt-words-ref pptr 3) #xdeadbeef "packed array ref[3]"))

(display "=== 3. C Header Generation & Layout Verification ===\n")
(let ((hdr (string-append
             (kernel-struct->c-header 'pcb
               '((pid u64)
                 (state u32)
                 (flags u32)
                 (cr3 u64)
                 (kstack raw-ptr)
                 (name (bytes 16))))
             "\n"
             (kernel-struct->c-header 'packed_pkt
               '((packed)
                 (tag u8)
                 (delta i32)
                 (sign-b i8)
                 (words (array u32 4)))))))
  (assert-true (> (string-length hdr) 100) "C header length > 100")
  ;; Print header for verification script
  (display "--- Generated C Header Start ---\n")
  (display hdr)
  (display "--- Generated C Header End ---\n"))

(if (> failed 0)
    (begin
      (display "FAILED with ")
      (display failed)
      (display " errors!\n")
      (exit 1))
    (begin
      (display "All kernel struct tests PASSED!\n")
      (exit 0)))

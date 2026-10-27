(import (scheme base)
        (scheme write)
        (scheme16 foreign))

(define-foreign-leaf k-smp-get-current-cpu () int64 "k_smp_get_current_cpu")
(define-foreign-leaf k-atomic-cmpxchg (pointer int32 int32) int32 "k_atomic_cmpxchg")
(define-foreign-leaf k-add-one (int32) int32 "k_add_one")
(define-foreign-leaf k-check-flag (bool) bool "k_check_flag")

(define (assert-equal expected actual msg)
  (if (equal? expected actual)
      (begin (display "PASS: ") (display msg) (newline))
      (begin
        (display "FAIL: ") (display msg) (newline)
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error "Assertion failed" msg))))

(define (main)
  (display "=== Running Fast / Leaf FFI Tests ===\n")
  (assert-equal 3 (k-smp-get-current-cpu) "k-smp-get-current-cpu returns 3")
  (assert-equal 43 (k-add-one 42) "k-add-one 42 returns 43")
  (assert-equal #f (k-check-flag #t) "k-check-flag invert #t returns #f")
  (assert-equal #t (k-check-flag #f) "k-check-flag invert #f returns #t")

  ;; Test cmpxchg with bytevector address
  (let ((bv (make-bytevector 8 0)))
    (bytevector-u8-set! bv 0 10)
    (let ((old1 (k-atomic-cmpxchg bv 10 20)))
      (assert-equal 10 old1 "cmpxchg matched old value 10")
      (assert-equal 20 (bytevector-u8-ref bv 0) "bytevector slot updated to 20"))
    (let ((old2 (k-atomic-cmpxchg bv 99 30)))
      (assert-equal 20 old2 "cmpxchg failed to match 99, returned 20")
      (assert-equal 20 (bytevector-u8-ref bv 0) "bytevector slot remained 20")))

  ;; Test cmpxchg with raw integer pointer address
  (let ((bv2 (make-bytevector 8 0)))
    (bytevector-u8-set! bv2 0 42)
    (let* ((c-ptr (bytevector->c-pointer bv2))
           (addr (c-pointer->address c-ptr)))
      (assert-equal 42 (k-atomic-cmpxchg addr 42 77) "cmpxchg with raw integer address matched 42")
      (assert-equal 77 (bytevector-u8-ref bv2 0) "bytevector slot updated to 77 via raw address")))

  (display "ALL FAST / LEAF FFI TESTS PASSED!\n"))

(main)

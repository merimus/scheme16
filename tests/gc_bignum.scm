(import (scheme base)
        (scheme write))

(define (assert-equal expected actual msg)
  (if (equal? expected actual)
      (begin
        (display "PASS: ") (display msg) (newline)
        (flush-output-port))
      (begin
        (display "FAIL: ") (display msg) (newline)
        (display "  Expected: ") (write expected) (newline)
        (display "  Got:      ") (write actual) (newline)
        (flush-output-port)
        (error 'assertion_failed msg))))

(define (test-bignum-gc)
  (display "--- Starting Bignum Allocation & GC Tests ---") (newline)

  ;; 1. Check fixnum vs bignum predicate
  (assert-equal #f (%bignum? 42) "%bignum? on fixnum is #f")

  ;; 2. Allocate a 3-limb positive bignum
  (let ((bn (%bignum-make 1 3)))
    (assert-equal #t (%bignum? bn) "%bignum? on allocated bignum is #t")
    (assert-equal 1 (%bignum-sign bn) "%bignum-sign is 1")
    (assert-equal 3 (%bignum-length bn) "%bignum-length is 3")

    ;; 3. Set and inspect limbs (base 2^32 digits)
    (%bignum-set! bn 0 12345)
    (%bignum-set! bn 1 4294967295)
    (%bignum-set! bn 2 17)

    (assert-equal 12345 (%bignum-ref bn 0) "limb 0 readback")
    (assert-equal 4294967295 (%bignum-ref bn 1) "limb 1 readback")
    (assert-equal 17 (%bignum-ref bn 2) "limb 2 readback")

    ;; 4. Trigger Minor GC and verify survival
    (collect-garbage 'minor #t)
    (assert-equal #t (%bignum? bn) "bignum survived minor GC")
    (assert-equal 12345 (%bignum-ref bn 0) "limb 0 intact after minor GC")
    (assert-equal 4294967295 (%bignum-ref bn 1) "limb 1 intact after minor GC")
    (assert-equal 17 (%bignum-ref bn 2) "limb 2 intact after minor GC")

    ;; 5. Trigger Major GC and verify survival
    (collect-garbage 'major #t)
    (assert-equal #t (%bignum? bn) "bignum survived major GC")
    (assert-equal 12345 (%bignum-ref bn 0) "limb 0 intact after major GC")
    (assert-equal 4294967295 (%bignum-ref bn 1) "limb 1 intact after major GC")
    (assert-equal 17 (%bignum-ref bn 2) "limb 2 intact after major GC"))

  ;; 6. Test Normalization to fixnum
  ;; 42 fits in fixnum
  (let ((small-bn (%bignum-make 1 1)))
    (%bignum-set! small-bn 0 42)
    (let ((norm (bignum-normalize small-bn)))
      (assert-equal 42 norm "normalized small bignum becomes fixnum 42")
      (assert-equal #f (%bignum? norm) "normalized fixnum is no longer %bignum?")))

  ;; -2^60 fits in fixnum (-1152921504606846976)
  ;; 2^60 in 32-bit limbs: 60 bits = 28 bits in limb 1, 32 bits in limb 0 (0)
  ;; limb 0 = 0, limb 1 = 2^28 = 268435456 (0x10000000)
  (let ((min-fix-bn (%bignum-make -1 2)))
    (%bignum-set! min-fix-bn 0 0)
    (%bignum-set! min-fix-bn 1 268435456)
    (let ((norm (bignum-normalize min-fix-bn)))
      (assert-equal -1152921504606846976 norm "normalized -2^60 becomes fixnum")
      (assert-equal #f (%bignum? norm) "normalized -2^60 is not %bignum?")))

  ;; 2^60 does NOT fit in signed 61-bit fixnum [-2^60, 2^60-1], so it stays bignum
  (let ((pos-overflow-bn (%bignum-make 1 2)))
    (%bignum-set! pos-overflow-bn 0 0)
    (%bignum-set! pos-overflow-bn 1 268435456)
    (let ((norm (bignum-normalize pos-overflow-bn)))
      (assert-equal #t (%bignum? norm) "2^60 remains a bignum after normalization")))

  (display "--- All Bignum GC & Normalization Tests PASSED ---") (newline))

(test-bignum-gc)

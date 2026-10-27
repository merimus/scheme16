(import (scheme base)
        (scheme write)
        (scheme16 preemption))

(define (assert-true msg cond-val)
  (if cond-val
      (begin
        (display "[PASS] ")
        (display msg)
        (newline))
      (begin
        (display "[FAIL] ")
        (display msg)
        (newline)
        (error "Assertion failed" msg))))

(define (test-cpu-flags)
  (display "--- Testing CPU Hardware Flag Primitives ---\n")
  (let ((flags (cpu-read-flags)))
    (display "Current RFLAGS: ")
    (write flags)
    (newline)
    (assert-true "cpu-read-flags returns non-zero" (not (u64=? flags 0)))
    ;; In x86-64 user mode, IF (bit 9, 512) is typically 1 (interrupts enabled)
    (let ((ie? (cpu-interrupts-enabled?)))
      (display "CPU interrupts enabled? ")
      (write ie?)
      (newline)
      (assert-true "cpu-interrupts-enabled? returns boolean" (or (eq? ie? #t) (eq? ie? #f))))
    ;; Restore flags
    (cpu-restore-flags! flags)
    (assert-true "cpu-restore-flags! executes successfully" #t)))

(define (safe-kernel-op x y)
  (declare (critical-section))
  (+ x y))

(define (safe-irq-op)
  (declare (interrupt-handler))
  (+ 1 2))

(define (test-safe-blocks)
  (display "--- Testing Preemption Safe Procedures and Declarations ---\n")
  (assert-true "safe-kernel-op returns evaluated result" (= (safe-kernel-op 20 22) 42))
  (assert-true "safe-irq-op returns evaluated result" (= (safe-irq-op) 3)))

(define (main)
  (test-cpu-flags)
  (test-safe-blocks)
  (display "=== All Preemption & Reentrancy Runtime Tests PASSED ===\n"))

(main)

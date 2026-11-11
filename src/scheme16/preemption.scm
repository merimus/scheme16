(define-library (scheme16 preemption)
  (export
    cpu-cli!
    cpu-sti!
    cpu-read-flags
    cpu-flags
    cpu-restore-flags!
    cpu-interrupts-enabled?
    with-interrupts-disabled
    with-spinlock-irqsave
    with-spinlock
    critical-section
    without-preemption
    allow-alloc
    without-allocations
    declare)
  (import (scheme base)
          (scheme16 primitives))
  (begin
    (define (cpu-flags) (cpu-read-flags))))

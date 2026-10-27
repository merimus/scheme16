(define-library (scheme thread)
  (export make-thread thread-start! thread-yield! thread-join!
          make-mutex mutex-lock! mutex-unlock! mutex-destroy!
          make-condition-variable condition-variable-wait!
          condition-variable-signal! condition-variable-broadcast!
          condition-variable-destroy!
          atomic-load atomic-store! atomic-fetch-add! atomic-cas!
          cpu-pause! cpu-mfence! cpu-sfence! cpu-lfence!)
  (import (scheme base))
  (begin
    (define (make-thread thunk)
      (sys-thread-make thunk))
    (define (thread-start! t)
      (sys-thread-start! t))
    (define (thread-yield!)
      (sys-thread-yield!))
    (define (thread-join! t)
      (sys-thread-join! t))
    (define (make-mutex)
      (sys-mutex-make))
    (define (mutex-lock! m)
      (sys-mutex-lock! m))
    (define (mutex-unlock! m)
      (sys-mutex-unlock! m))
    (define (mutex-destroy! m)
      (sys-mutex-destroy! m))
    (define (make-condition-variable)
      (sys-condvar-make))
    (define (condition-variable-wait! cv m)
      (sys-condvar-wait! cv m))
    (define (condition-variable-signal! cv)
      (sys-condvar-signal! cv))
    (define (condition-variable-broadcast! cv)
      (sys-condvar-broadcast! cv))
    (define (condition-variable-destroy! cv)
      (sys-condvar-destroy! cv))))

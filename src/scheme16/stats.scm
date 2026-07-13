(define-library (scheme16 stats)
  (export stats-enabled?
          stats-enabled-set!
          stats-increment-contified!
          stats-increment-unboxed-flonum-op!
          stats-increment-boxed-flonum-op!
          stats-increment-fused-branch!
          stats-increment-dynamic-closure!
          stats-increment-static-closure!
          stats-get-contified
          stats-get-unboxed-flonum-ops
          stats-get-boxed-flonum-ops
          stats-get-fused-branches
          stats-get-dynamic-closures
          stats-get-static-closures
          stats-reset!
          stats-dump)
  (import (scheme base)
          (scheme write))
  (begin
    (define enabled-box (list #f))
    (define contified-box (list 0))
    (define unboxed-flonum-ops-box (list 0))
    (define boxed-flonum-ops-box (list 0))
    (define fused-branches-box (list 0))
    (define dynamic-closures-box (list 0))
    (define static-closures-box (list 0))

    (define (stats-enabled?) (car enabled-box))
    (define (stats-enabled-set! val) (set-car! enabled-box val))

    (define (stats-increment-contified!)
      (set-car! contified-box (+ (car contified-box) 1)))
    (define (stats-increment-unboxed-flonum-op!)
      (set-car! unboxed-flonum-ops-box (+ (car unboxed-flonum-ops-box) 1)))
    (define (stats-increment-boxed-flonum-op!)
      (set-car! boxed-flonum-ops-box (+ (car boxed-flonum-ops-box) 1)))
    (define (stats-increment-fused-branch!)
      (set-car! fused-branches-box (+ (car fused-branches-box) 1)))
    (define (stats-increment-dynamic-closure!)
      (set-car! dynamic-closures-box (+ (car dynamic-closures-box) 1)))
    (define (stats-increment-static-closure!)
      (set-car! static-closures-box (+ (car static-closures-box) 1)))

    (define (stats-get-contified) (car contified-box))
    (define (stats-get-unboxed-flonum-ops)
      (let ((res (- (car unboxed-flonum-ops-box) (car boxed-flonum-ops-box))))
        (if (< res 0) 0 res)))
    (define (stats-get-boxed-flonum-ops) (car boxed-flonum-ops-box))
    (define (stats-get-fused-branches) (car fused-branches-box))
    (define (stats-get-dynamic-closures) (car dynamic-closures-box))
    (define (stats-get-static-closures) (car static-closures-box))

    (define (stats-reset!)
      (set-car! contified-box 0)
      (set-car! unboxed-flonum-ops-box 0)
      (set-car! boxed-flonum-ops-box 0)
      (set-car! fused-branches-box 0)
      (set-car! dynamic-closures-box 0)
      (set-car! static-closures-box 0))

    (define (stats-dump)
      (let ((err (current-error-port)))
        (display "==================================================\n" err)
        (display "             COMPILER OPTIMIZATION STATS\n" err)
        (display "==================================================\n" err)
        (display "Contified Local Procedures:    " err) (display (stats-get-contified) err) (newline err)
        (display "Raw Unboxed Flonum Ops Box:    " err) (display (car unboxed-flonum-ops-box) err) (newline err)
        (display "Raw Boxed Flonum Ops Box:      " err) (display (car boxed-flonum-ops-box) err) (newline err)
        (display "Unboxed Flonum Operations:     " err) (display (stats-get-unboxed-flonum-ops) err) (newline err)
        (display "Boxed Flonum Operations:       " err) (display (stats-get-boxed-flonum-ops) err) (newline err)
        (display "Fused Comparison Branches:     " err) (display (stats-get-fused-branches) err) (newline err)
        (display "Static Closures Hoisted:       " err) (display (stats-get-static-closures) err) (newline err)
        (display "Dynamic Closures Allocated:    " err) (display (stats-get-dynamic-closures) err) (newline err)
        (display "==================================================\n" err)))
  ))

(define-library (scheme16 stats)
  (export stats-enabled?
          stats-enabled-set!
          stats-increment-contified!
          stats-increment-unboxed-flonum-op!
          stats-increment-boxed-flonum-op!
          stats-increment-fused-branch!
          stats-increment-dynamic-closure!
          stats-increment-static-closure!
          stats-increment-sra-scalar!
          stats-increment-licm-hoisted!
          stats-get-contified
          stats-get-unboxed-flonum-ops
          stats-get-boxed-flonum-ops
          stats-get-fused-branches
          stats-get-dynamic-closures
          stats-get-static-closures
          stats-get-sra-scalars
          stats-get-licm-hoisted
          stats-record-pass-time!
          stats-time-pass
          stats-reset!
          stats-dump)
  (import (scheme base)
          (scheme write)
          (scheme time))
  (begin
    (define enabled-box (list #f))
    (define contified-box (list 0))
    (define unboxed-flonum-ops-box (list 0))
    (define boxed-flonum-ops-box (list 0))
    (define fused-branches-box (list 0))
    (define dynamic-closures-box (list 0))
    (define static-closures-box (list 0))
    (define sra-scalars-box (list 0))
    (define licm-hoisted-box (list 0))
    (define pass-times-box (list '()))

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
    (define (stats-increment-sra-scalar!)
      (set-car! sra-scalars-box (+ (car sra-scalars-box) 1)))
    (define (stats-increment-licm-hoisted!)
      (set-car! licm-hoisted-box (+ (car licm-hoisted-box) 1)))

    (define (stats-record-pass-time! name duration-sec)
      (let ((cell (assoc name (car pass-times-box))))
        (if cell
            (set-cdr! cell (+ (cdr cell) duration-sec))
            (set-car! pass-times-box (append (car pass-times-box) (list (cons name duration-sec)))))))

    (define (stats-time-pass name thunk)
      (if (stats-enabled?)
          (let* ((t0 (current-jiffy))
                 (res (thunk))
                 (t1 (current-jiffy))
                 (jps (jiffies-per-second))
                 (duration (if (> jps 0) (/ (- t1 t0) (* jps 1.0)) 0.0)))
            (stats-record-pass-time! name duration)
            res)
          (thunk)))

    (define (stats-get-contified) (car contified-box))
    (define (stats-get-unboxed-flonum-ops)
      (let ((res (- (car unboxed-flonum-ops-box) (car boxed-flonum-ops-box))))
        (if (< res 0) 0 res)))
    (define (stats-get-boxed-flonum-ops) (car boxed-flonum-ops-box))
    (define (stats-get-fused-branches) (car fused-branches-box))
    (define (stats-get-dynamic-closures) (car dynamic-closures-box))
    (define (stats-get-static-closures) (car static-closures-box))
    (define (stats-get-sra-scalars) (car sra-scalars-box))
    (define (stats-get-licm-hoisted) (car licm-hoisted-box))

    (define (stats-reset!)
      (set-car! contified-box 0)
      (set-car! unboxed-flonum-ops-box 0)
      (set-car! boxed-flonum-ops-box 0)
      (set-car! fused-branches-box 0)
      (set-car! dynamic-closures-box 0)
      (set-car! static-closures-box 0)
      (set-car! sra-scalars-box 0)
      (set-car! licm-hoisted-box 0)
      (set-car! pass-times-box '()))

    (define (stats-dump)
      (let ((err (current-error-port)))
        (display "==================================================\n" err)
        (display "             COMPILER OPTIMIZATION STATS\n" err)
        (display "==================================================\n" err)
        (display "Contified Local Procedures:    " err) (display (stats-get-contified) err) (newline err)
        (display "Unboxed Flonum Operations:     " err) (display (stats-get-unboxed-flonum-ops) err) (newline err)
        (display "Boxed Flonum Operations:       " err) (display (stats-get-boxed-flonum-ops) err) (newline err)
        (display "Fused Comparison Branches:     " err) (display (stats-get-fused-branches) err) (newline err)
        (display "Static Closures Hoisted:       " err) (display (stats-get-static-closures) err) (newline err)
        (display "Dynamic Closures Allocated:    " err) (display (stats-get-dynamic-closures) err) (newline err)
        (display "Scalar-Replaced Aggregates:    " err) (display (stats-get-sra-scalars) err) (newline err)
        (display "Loop-Invariant Hoisted Exprs:  " err) (display (stats-get-licm-hoisted) err) (newline err)
        (display "--------------------------------------------------\n" err)
        (display "             INDIVIDUAL PASS TIMINGS\n" err)
        (display "--------------------------------------------------\n" err)
        (for-each (lambda (p)
                    (let ((name (car p))
                          (sec (cdr p)))
                      (display name err)
                      (let loop ((i (string-length name)))
                        (if (< i 31)
                            (begin (display " " err) (loop (+ i 1)))
                            #f))
                      (display sec err)
                      (display " s\n" err)))
                  (car pass-times-box))
        (display "==================================================\n" err)))
  ))

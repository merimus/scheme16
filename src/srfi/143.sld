(define-library (srfi 143)
  (export
    fx-width fx-greatest fx-least
    fixnum?
    fx=? fx<? fx>? fx<=? fx>=?
    fxzero? fxpositive? fxnegative? fxodd? fxeven?
    fxmax fxmin
    fx+ fx- fx*
    fxneg fxabs fxsquare fxsqrt
    fxnot fxand fxor fxxor
    fxarithmetic-shift fxarithmetic-shift-left fxarithmetic-shift-right
  )
  (cond-expand
    (freestanding
      (begin
        (define fx-width 61)
        (define fx-greatest 1152921504606846975)
        (define fx-least -1152921504606846976)

        (define (fixnum? x)
          (and (integer? x) (%bin>= x fx-least) (%bin<= x fx-greatest)))

        (define (fx=? a b) (%bin= a b))
        (define (fx<? a b) (%bin< a b))
        (define (fx>? a b) (%bin> a b))
        (define (fx<=? a b) (%bin<= a b))
        (define (fx>=? a b) (%bin>= a b))

        (define (fxzero? x) (%bin= x 0))
        (define (fxpositive? x) (%bin> x 0))
        (define (fxnegative? x) (%bin< x 0))
        (define (fxodd? x) (if (%bin= (%and x 1) 0) #f #t))
        (define (fxeven? x) (%bin= (%and x 1) 0))

        (define (fxmax a b) (if (%bin> a b) a b))
        (define (fxmin a b) (if (%bin< a b) a b))

        (define (fx+ a b) (%bin+ a b))
        (define (fx- a b) (%bin- a b))
        (define (fx* a b) (%bin* a b))

        (define (fxneg x) (%bin- 0 x))
        (define (fxabs x) (if (%bin< x 0) (%bin- 0 x) x))
        (define (fxsquare x) (%bin* x x))
        (define (fxsqrt x)
          (if (%bin<= x 0)
              0
              (let loop ((lo 1) (hi x) (ans 0))
                (if (%bin> lo hi)
                    ans
                    (let ((mid (%ashift (%bin+ lo hi) -1)))
                      (if (%bin<= mid (quotient x mid))
                          (loop (%bin+ mid 1) hi mid)
                          (loop lo (%bin- mid 1) ans)))))))

        (define (fxnot x) (%not x))
        (define (fxand a b) (%and a b))
        (define (fxor a b) (%or a b))
        (define (fxxor a b) (%xor a b))

        (define (fxarithmetic-shift a count) (%ashift a count))
        (define (fxarithmetic-shift-left a count) (%ashift a count))
        (define (fxarithmetic-shift-right a count) (%ashift a (%bin- 0 count)))))
    (else
      (import (scheme base) (scheme inexact) (scheme16 compat))
      (include "143.scm"))))

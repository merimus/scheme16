;; Ported SRFI-143 Fixnum Library for Scheme16

(define fx-width 61)
(define fx-greatest 1152921504606846975)
(define fx-least -1152921504606846976)

(define (fixnum? x)
  (and (integer? x) (>= x fx-least) (<= x fx-greatest)))

(define (fx=? a b) (= a b))
(define (fx<? a b) (< a b))
(define (fx>? a b) (> a b))
(define (fx<=? a b) (<= a b))
(define (fx>=? a b) (>= a b))

(define (fxzero? x) (zero? x))
(define (fxpositive? x) (positive? x))
(define (fxnegative? x) (negative? x))
(define (fxodd? x) (odd? x))
(define (fxeven? x) (even? x))

(define (fxmax a b) (max a b))
(define (fxmin a b) (min a b))

(define (fx+ a b) (+ a b))
(define (fx- a b) (- a b))
(define (fx* a b) (* a b))

(define (fxneg x) (- x))
(define (fxabs x) (abs x))
(define (fxsquare x) (* x x))
(define (fxsqrt x) (flonum->integer (sqrt x)))

(define (fxnot x) (%not x))
(define (fxand a b) (%and a b))
(define (fxor a b) (%or a b))
(define (fxxor a b) (%xor a b))

(define (fxarithmetic-shift a count) (%ashift a count))
(define (fxarithmetic-shift-left a count) (%ashift a count))
(define (fxarithmetic-shift-right a count) (%ashift a (- count)))

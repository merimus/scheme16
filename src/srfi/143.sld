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
  (import (scheme base) (scheme inexact) (scheme16 compat))
  (include "143.scm"))

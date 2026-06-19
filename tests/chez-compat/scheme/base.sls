(library (scheme base)
  (export
    define define-syntax syntax-rules let let* letrec letrec* if not < > = <= >= + - * / quotient remainder modulo even? odd? zero? positive? negative? abs max min
    car cdr cons list caar cadr cdar cddr caaar caadr cadar caddr cdaar cdadr cddar cdddr cadddr length list? reverse append member memq memv assoc assq assv list-ref list-tail make-vector vector vector-ref vector-set! vector-length vector->list list->vector
    make-string string string-ref string-set! string-length string-append
    char? char=? char<? char>? char<=? char>=? char->integer integer->char
    boolean? eq? eqv? equal?
    procedure? apply call-with-current-continuation call/cc call/dc call-with-downward-continuation
    values call-with-values
    vector? string? symbol? number? integer? real? null? pair?
    set! begin cond case else => and or lambda map for-each do void expt
    error quote quasiquote unquote unquote-splicing command-line get-environment-variable set-car! set-cdr!
    fl+ fl- fl* fl/ fl= fl< fl> fl<= fl>= flonum? integer->flonum
    make-bytevector bytevector-u8-ref bytevector-u8-set! bytevector-length bytevector?
    )
  (import (chezscheme))
  (begin
    (define get-environment-variable getenv)
    (define integer->flonum exact->inexact)
    (define call/dc call/cc)
    (define call-with-downward-continuation call-with-current-continuation)))

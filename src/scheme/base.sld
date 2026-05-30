(define-library (scheme base)
  (export
    ;; Core Primitives
    + - = < > eq? integer? boolean? symbol? pair? null? string? procedure?
    error call/cc raise collect-garbage vector? vector-length vector-ref
    vector-set! make-vector bytevector? bytevector-length bytevector-u8-ref
    bytevector-u8-set! make-bytevector read-file string-append code->string
    cons car cdr set-car! set-cdr! display

    ;; Derived Procedures
    not equal? eqv? add1 sub1 map for-each length reverse append member memq memv assoc assq assv list?
    zero? positive? negative? odd? even? abs max min list list-tail list-ref write newline
    cadr cddr caddr cdddr cadddr

    ;; Derived Macros (standard syntax-rules templates)
    cond case when unless and or)
  (import)
  (include "base.scm"))

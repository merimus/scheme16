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
    zero? positive? negative? odd? even? abs max min <= >= list list-tail list-ref write newline
    cadr cddr caddr cdddr cadddr
    open-input-file open-output-file close-port close-input-port close-output-port
    read-char write-char port? eof-object? current-input-port current-output-port
    vector->list list->vector vector-copy vector-fill! string->list list->string string-copy
    char? char=? char<? char>? char<=? char>=? char-alphabetic? char-numeric? char-whitespace?
    char-upper-case? char-lower-case? char-upcase char-downcase char-ci=? char-ci<? char-ci>? char-ci<=? char-ci>=?
    promise? make-promise force delay delay-force
    command-line get-environment-variable

    ;; Derived Macros (standard syntax-rules templates)
    cond case when unless and or)
  (import)
  (begin
    (define-syntax delay
      (syntax-rules ()
        ((delay expr)
         (make-promise #f (lambda () expr)))))

    (define-syntax delay-force
      (syntax-rules ()
        ((delay-force expr)
         (make-promise #f (lambda () (force expr)))))))
  (include "base.scm"))

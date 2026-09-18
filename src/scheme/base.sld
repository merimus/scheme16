(define-library (scheme base)
  (export
    ;; Core Primitives
    + - * / = < > <= >= binary-+ binary-- binary-* binary-/ binary-= binary-< binary-> binary-<= binary->=
    eq? integer? boolean? symbol? pair? null? string? procedure?
    error call/cc call-with-current-continuation call/dc call-with-downward-continuation sys-rewind-winds raise collect-garbage vector? vector-length vector-ref
    vector-set! make-vector bytevector? bytevector-length bytevector-u8-ref
    bytevector-u8-set! make-bytevector bytevector bytevector->list bytevector-copy! string-append code->string
    cons car cdr set-car! set-cdr! display

    ;; Derived Procedures
    not equal? eqv? add1 sub1 map for-each length reverse append member memq memv assoc assq assv list? number? number->string string->number round exact? inexact? exact inexact logand logior logxor lognot ash
    rational? real? complex? numerator denominator real-part imag-part allocate-rational allocate-complex make-rectangular
    zero? positive? negative? odd? even? abs max min gcd lcm list list-tail list-ref write newline expt
    caar cdar cadr cddr caddr cdddr cadddr
    open-input-file open-output-file open-binary-input-file open-binary-output-file close-port close-input-port close-output-port
    open-input-string open-output-string get-output-string open-input-bytevector open-output-bytevector get-output-bytevector
    read-char read-char-from-port read-line peek-char peek-char-from-port write-char write-char-to-port write-string write-char-int write-u8 read-u8 write-bytevector flush-output-port port? input-port? output-port? eof-object eof-object? current-input-port current-output-port current-error-port
    vector->list list->vector vector vector-copy vector-fill! vector-map vector-for-each string->list list->string string-copy string-copy! string=? string<? string>? string<=? string>=? string-ci=? string-ci<? string-ci>? string-ci<=? string-ci>=? substring make-string string string-ref string-ref-int string-set! string-set-int! flonum->string
    char? char=? char<? char>? char<=? char>=? char-alphabetic? char-numeric? char-whitespace?
    char-upper-case? char-lower-case? char-upcase char-downcase char-ci=? char-ci<? char-ci>? char-ci<=? char-ci>=?
    promise? make-promise force delay delay-force
    values call-with-values
    command-line get-environment-variable
    error-object? error-object-message error-object-irritants make-error-object
    dynamic-wind make-parameter
    sys-open sys-read sys-write sys-close
    exact-integer? square truncate floor ceiling exact-integer-sqrt integer-length string-ci=? utf8->string string->utf8 apply

    ;; Derived Macros (standard syntax-rules templates)
    call/cc call-with-current-continuation call/dc call-with-downward-continuation
    cond case when unless and or define-record-type let-values let*-values letrec* do parameterize quasiquote unquote unquote-splicing else =>)
  (import)
  (begin
    (define-syntax call/cc
      (syntax-rules ()
        ((call/cc receiver)
         (%primitive-call/cc receiver))))

    (define-syntax call-with-current-continuation
      (syntax-rules ()
        ((call-with-current-continuation receiver)
         (%primitive-call/cc receiver))))

    (define-syntax call/dc
      (syntax-rules ()
        ((call/dc receiver)
         (%primitive-call/dc receiver))))

    (define-syntax call-with-downward-continuation
      (syntax-rules ()
        ((call-with-downward-continuation receiver)
         (%primitive-call/dc receiver))))

    (define-syntax delay
      (syntax-rules ()
        ((delay expr)
         (make-promise #f (lambda () expr)))))

    (define-syntax delay-force
      (syntax-rules ()
        ((delay-force expr)
         (make-promise #f (lambda () (force expr))))))

    (define-syntax %unary->int
      (syntax-rules ()
        ((%unary->int ()) 0)
        ((%unary->int (x)) 1)
        ((%unary->int (x x)) 2)
        ((%unary->int (x x x)) 3)
        ((%unary->int (x x x x)) 4)
        ((%unary->int (x x x x x)) 5)
        ((%unary->int (x x x x x x)) 6)
        ((%unary->int (x x x x x x x)) 7)
        ((%unary->int (x x x x x x x x)) 8)
        ((%unary->int (x x x x x x x x x)) 9)
        ((%unary->int (x x x x x x x x x x)) 10)
        ((%unary->int (x x x x x x x x x x x)) 11)
        ((%unary->int (x x x x x x x x x x x x)) 12)
        ((%unary->int (x x x x x x x x x x x x x)) 13)
        ((%unary->int (x x x x x x x x x x x x x x)) 14)
        ((%unary->int (x x x x x x x x x x x x x x x)) 15)
        ((%unary->int (x x x x x x x x x x x x x x x x)) 16)
        ((%unary->int (x x x x x x x x x x x x x x x x x)) 17)
        ((%unary->int (x x x x x x x x x x x x x x x x x x)) 18)
        ((%unary->int (x x x x x x x x x x x x x x x x x x x)) 19)
        ((%unary->int (x x x x x x x x x x x x x x x x x x x x)) 20)))

    (define-syntax %define-record-fields
      (syntax-rules ()
        ((%define-record-fields type predicate index)
         (void))
        ((%define-record-fields type predicate index (field accessor) rest ...)
         (begin
           (define (accessor x)
             (if (predicate x)
                 (vector-ref x (%unary->int index))
                 (error 'record_accessor_type_mismatch 'type x)))
           (%define-record-fields type predicate (x . index) rest ...)))
        ((%define-record-fields type predicate index (field accessor mutator) rest ...)
         (begin
           (define (accessor x)
             (if (predicate x)
                 (vector-ref x (%unary->int index))
                 (error 'record_accessor_type_mismatch 'type x)))
           (define (mutator x val)
             (if (predicate x)
                 (vector-set! x (%unary->int index) val)
                 (error 'record_mutator_type_mismatch 'type x)))
           (%define-record-fields type predicate (x . index) rest ...)))))

    (define-syntax define-record-type
      (syntax-rules ()
        ((define-record-type type (constructor field ...) predicate field-spec ...)
         (begin
           (define (predicate x)
             (and (vector? x)
                  (>= (vector-length x) 2)
                  (eq? (vector-ref x 0) 'record)
                  (eq? (vector-ref x 1) 'type)))
           (define (constructor field ...)
             (vector 'record 'type field ...))
           (%define-record-fields type predicate (x x) field-spec ...)))))

    (define-syntax let-values
      (syntax-rules ()
        ((let-values (?binding ...) ?body0 ?body1 ...)
         (let-values "bind" (?binding ...) () (begin ?body0 ?body1 ...)))

        ((let-values "bind" () ?tmps ?body)
         (let ?tmps ?body))

        ((let-values "bind" ((?b0 ?e0) ?binding ...) ?tmps ?body)
         (let-values "mktmp" ?b0 ?e0 () (?binding ...) ?tmps ?body))

        ((let-values "mktmp" () ?e0 ?args ?bindings ?tmps ?body)
         (call-with-values
           (lambda () ?e0)
           (lambda ?args
             (let-values "bind" ?bindings ?tmps ?body))))

        ((let-values "mktmp" (?a . ?b) ?e0 (?arg ...) ?bindings (?tmp ...) ?body)
         (let-values "mktmp" ?b ?e0 (?arg ... x) ?bindings (?tmp ... (?a x)) ?body))

        ((let-values "mktmp" ?a ?e0 (?arg ...) ?bindings (?tmp ...) ?body)
         (call-with-values
           (lambda () ?e0)
           (lambda (?arg ... . x)
             (let-values "bind" ?bindings (?tmp ... (?a x)) ?body))))))

    (define-syntax let*-values
      (syntax-rules ()
        ((let*-values () ?body0 ?body1 ...)
         (begin ?body0 ?body1 ...))

        ((let*-values (?binding0 ?binding1 ...) ?body0 ?body1 ...)
         (let-values (?binding0)
           (let*-values (?binding1 ...) ?body0 ?body1 ...)))))

    (define-syntax letrec*
      (syntax-rules ()
        ((letrec* ((var init) ...) body1 body2 ...)
         (let ((var #f) ...)
           (set! var init) ...
           (begin body1 body2 ...)))))

    (define-syntax values
      (syntax-rules ()
        ((values)
         (list (string->symbol "values-tuple")))
        ((values x)
         x)
        ((values x y ...)
         (cons (string->symbol "values-tuple") (list x y ...)))))

    (define-syntax parameterize
      (syntax-rules ()
        ((parameterize () body1 body2 ...)
         (let () body1 body2 ...))
        ((parameterize ((param val) rest ...) body1 body2 ...)
         (let ((p param)
               (v val))
           (let ((prev #f))
             (dynamic-wind
               (lambda ()
                 (set! prev (p))
                 (p v))
               (lambda ()
                 (parameterize (rest ...) body1 body2 ...))
               (lambda ()
                 (p prev)))))))))
  (include "base.scm")
  (include "port.scm"))

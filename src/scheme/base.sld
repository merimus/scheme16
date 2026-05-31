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
    error-object? error-object-message error-object-irritants make-error-object

    ;; Derived Macros (standard syntax-rules templates)
    cond case when unless and or define-record-type)
  (import)
  (begin
    (define-syntax delay
      (syntax-rules ()
        ((delay expr)
         (make-promise #f (lambda () expr)))))

    (define-syntax delay-force
      (syntax-rules ()
        ((delay-force expr)
         (make-promise #f (lambda () (force expr))))))

    (define-syntax %define-record-fields
      (syntax-rules ()
        ((%define-record-fields type predicate)
         (void))
        ((%define-record-fields type predicate (field accessor) rest ...)
         (begin
           (define (accessor x)
             (if (predicate x)
                 (let ((cell (assq 'field (cddr x))))
                   (if cell (cdr cell) (error 'record_accessor_field_not_found 'field)))
                 (error 'record_accessor_type_mismatch 'type)))
           (%define-record-fields type predicate rest ...)))
        ((%define-record-fields type predicate (field accessor mutator) rest ...)
         (begin
           (define (accessor x)
             (if (predicate x)
                 (let ((cell (assq 'field (cddr x))))
                   (if cell (cdr cell) (error 'record_accessor_field_not_found 'field)))
                 (error 'record_accessor_type_mismatch 'type)))
           (define (mutator x val)
             (if (predicate x)
                 (let ((cell (assq 'field (cddr x))))
                   (if cell (set-cdr! cell val) (error 'record_mutator_field_not_found 'field)))
                 (error 'record_mutator_type_mismatch 'type)))
           (%define-record-fields type predicate rest ...)))))

    (define-syntax define-record-type
      (syntax-rules ()
        ((define-record-type type (constructor field ...) predicate field-spec ...)
         (begin
           (define (predicate x)
             (and (pair? x)
                  (eq? (car x) 'record)
                  (pair? (cdr x))
                  (eq? (cadr x) 'type)))
           (define (constructor field ...)
             (cons 'record (cons 'type (list (cons 'field field) ...))))
           (%define-record-fields type predicate field-spec ...))))))
  (include "base.scm"))

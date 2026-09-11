(define-library (scheme16 primitives)
  (export primitive-procedure-arity parse-primitive?)
  (import (scheme base))
  (begin
    (define prims-arity-0 '(gensym void collect-garbage %eof-object %current-second %current-jiffy sys-thread-yield! sys-get-active-winds sys-mutex-make sys-condvar-make))
    (define prims-arity-1 '(add1 sub1 car cdr integer? char? boolean? symbol? pair? null? string? procedure?
                            symbol->string %symbol-hash symbol-hash string->symbol string-length vector-length char->integer integer->char raise
                            vector? bytevector? bytevector-length code->string file-exists? delete-file
                            flonum? integer->flonum %heap-ptr? flonum->integer %sin %cos %tan %asin %acos
                            %atan %log %exp %sqrt %nan? %infinite? %finite? %not list->vector sys-close
                            %object-address %bignum? %bignum-sign %bignum-length bignum-normalize %bignum-abs
                            sys-mutex-lock! sys-mutex-unlock! sys-mutex-destroy! sys-condvar-destroy! sys-exit sys-thread-make sys-thread-start! sys-thread-join!
                            sys-condvar-broadcast! sys-condvar-signal! sys-set-active-winds!
                            command-line get-environment-variable call/cc call-with-current-continuation %string-append-multi))
    (define prims-arity-2 '(%bin+ %bin- %bin* %bin<= %bin>= %bin= %bin< %bin> cons eq? set-car! set-cdr!
                            string-ref-int vector-ref bytevector-u8-ref %string-append %bignum-make %bignum-ref
                            %heap-ref %atan2 %and %or %xor %ashift sys-read sys-write
                            sys-condvar-wait! sys-open with-exception-handler call/dc call-with-downward-continuation))
    (define prims-arity-3 '(vector-set! bytevector-u8-set! %heap-set! string-set-int! %bytevector-slice->string %bignum-set!))
    (define prims-arity-5 '(%bytevector-copy!))

    (define prims-parse '(add1 sub1 %bin+ %bin- %bin* %bin<= %bin>= let letrec if begin %bin= %bin< %bin> cons car cdr set-car! set-cdr! lambda trigger-stackmap-dump eq? integer? char? boolean? symbol? pair? null? string? procedure? error quote gensym symbol->string %symbol-hash symbol-hash string->symbol string-length string-ref-int string-set-int! char->integer void integer->char call/cc call-with-current-continuation call/dc call-with-downward-continuation %primitive-call/dc with-exception-handler raise collect-garbage vector? vector-length vector-ref vector-set! bytevector? bytevector-length bytevector-u8-ref bytevector-u8-set! %string-append %string-append-multi %bytevector-copy! code->string %bytevector-slice->string command-line get-environment-variable file-exists? delete-file quotient remainder modulo fl+ fl- fl* fl/ fl= fl< fl> fl<= fl>= flonum? integer->flonum %primitive-call/cc set! allocate-raw-nursery-object %heap-ref %heap-set! %heap-ptr? %heap-tag %object-address %eof-object flonum->integer %sin %cos %tan %asin %acos %atan %atan2 %log %exp %sqrt %nan? %infinite? %finite? %current-second %current-jiffy quasiquote unquote unquote-splicing %and %or %xor %not %ashift %bignum? %bignum-make %bignum-ref %bignum-set! %bignum-sign %bignum-length bignum-normalize %bignum-abs sys-open sys-read sys-write sys-close sys-exit sys-thread-make sys-thread-start! sys-thread-yield! sys-thread-join! sys-mutex-make sys-mutex-lock! sys-mutex-unlock! sys-mutex-destroy! sys-condvar-make sys-condvar-wait! sys-condvar-signal! sys-condvar-broadcast! sys-condvar-destroy! sys-get-active-winds sys-set-active-winds!))

    (define (primitive-procedure-arity sym)
      (cond
        ((memq sym prims-arity-0) 0)
        ((memq sym prims-arity-1) 1)
        ((memq sym prims-arity-2) 2)
        ((memq sym prims-arity-3) 3)
        ((memq sym prims-arity-5) 5)
        (else #f)))

    (define (parse-primitive? sym)
      (if (memq sym prims-parse) #t #f))
  ))

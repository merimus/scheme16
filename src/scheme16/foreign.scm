(define-library (scheme16 foreign)
  (export define-foreign
          c-pointer?
          c-null?
          c-null-pointer
          c-pointer->address
          address->c-pointer
          c-malloc
          c-calloc
          c-free
          make-pinned-bytevector
          bytevector->c-pointer
          c-ref-u8
          c-set-u8!
          c-ref-s32
          c-set-s32!
          c-ref-s64
          c-set-s64!
          c-ref-f64
          c-set-f64!
          c-ref-pointer
          c-set-pointer!
          c-string->string
          string->c-string
          foreign-load-library
          foreign-dlsym
          foreign-dlerror
          make-c-callback)
  (import (scheme base))
  (begin
    (define-foreign c-pointer? (scheme-val) scheme-val "scheme_c_pointer_p")
    (define-foreign c-null? (scheme-val) scheme-val "scheme_c_null_p")
    (define-foreign %c-null-pointer (int) scheme-val "scheme_c_null_pointer")
    (define (c-null-pointer) (%c-null-pointer 0))
    (define-foreign c-pointer->address (scheme-val) scheme-val "scheme_c_pointer_to_address")
    (define-foreign %address->c-pointer (scheme-val int) scheme-val "scheme_address_to_c_pointer")
    (define (address->c-pointer addr) (%address->c-pointer addr 0))

    (define-foreign %c-malloc (scheme-val int) scheme-val "scheme_c_malloc")
    (define (c-malloc size) (%c-malloc size 0))
    (define-foreign %c-calloc (scheme-val scheme-val int) scheme-val "scheme_c_calloc")
    (define (c-calloc count size) (%c-calloc count size 0))
    (define-foreign c-free (scheme-val) scheme-val "scheme_c_free")

    (define-foreign %make-pinned-bytevector (scheme-val scheme-val int) scheme-val "scheme_make_pinned_bytevector")
    (define (make-pinned-bytevector k . rest)
      (let ((fill (if (null? rest) 0 (car rest))))
        (%make-pinned-bytevector k fill 0)))
    (define-foreign %bytevector->c-pointer (scheme-val int) scheme-val "scheme_bytevector_to_c_pointer")
    (define (bytevector->c-pointer bv) (%bytevector->c-pointer bv 0))

    (define-foreign c-ref-u8 (scheme-val scheme-val) scheme-val "scheme_c_ref_u8")
    (define-foreign c-set-u8! (scheme-val scheme-val scheme-val) scheme-val "scheme_c_set_u8")
    (define-foreign c-ref-s32 (scheme-val scheme-val) scheme-val "scheme_c_ref_s32")
    (define-foreign c-set-s32! (scheme-val scheme-val scheme-val) scheme-val "scheme_c_set_s32")
    (define-foreign c-ref-s64 (scheme-val scheme-val) scheme-val "scheme_c_ref_s64")
    (define-foreign c-set-s64! (scheme-val scheme-val scheme-val) scheme-val "scheme_c_set_s64")
    (define-foreign %c-ref-f64 (scheme-val scheme-val int) scheme-val "scheme_c_ref_f64")
    (define (c-ref-f64 ptr off) (%c-ref-f64 ptr off 0))
    (define-foreign c-set-f64! (scheme-val scheme-val scheme-val) scheme-val "scheme_c_set_f64")
    (define-foreign %c-ref-pointer (scheme-val scheme-val int) scheme-val "scheme_c_ref_pointer")
    (define (c-ref-pointer ptr off) (%c-ref-pointer ptr off 0))
    (define-foreign c-set-pointer! (scheme-val scheme-val scheme-val) scheme-val "scheme_c_set_pointer")

    (define-foreign %c-string->string (scheme-val int) scheme-val "scheme_c_string_to_string")
    (define (c-string->string ptr) (%c-string->string ptr 0))
    (define-foreign %string->c-string (scheme-val int) scheme-val "scheme_string_to_c_string")
    (define (string->c-string str) (%string->c-string str 0))

    (define-foreign %foreign-load-library (scheme-val int) scheme-val "scheme_foreign_load_library")
    (define (foreign-load-library path) (%foreign-load-library path 0))
    (define-foreign %foreign-dlsym (scheme-val scheme-val int) scheme-val "scheme_foreign_dlsym")
    (define (foreign-dlsym handle sym) (%foreign-dlsym handle sym 0))
    (define-foreign %foreign-dlerror (int) scheme-val "scheme_foreign_dlerror")
    (define (foreign-dlerror) (%foreign-dlerror 0))

    (define-foreign %make-c-callback-raw (scheme-val scheme-val int) scheme-val "scheme_make_c_callback")
    ;; (make-c-callback proc [arg-types [ret-type]])
    (define (make-c-callback proc . rest)
      (let* ((arg-types (if (null? rest) '(pointer pointer) (car rest)))
             (ret-type (if (or (null? rest) (null? (cdr rest))) 'int (cadr rest)))
             (argc (length arg-types))
             (type-code (lambda (t)
                          (if (memq t '(pointer c-pointer)) 1 0)))
             (args-bits (let loop ((ts arg-types) (i 0) (acc 0))
                          (if (null? ts)
                              acc
                              (let ((bit (type-code (car ts)))
                                    (shift (+ 3 (* i 2))))
                                (loop (cdr ts) (+ i 1)
                                      (+ acc (* bit (expt 2 shift))))))))
             (ret-bits (* (type-code ret-type) 2048))
             (sig (+ argc args-bits ret-bits)))
        (%make-c-callback-raw proc sig 0)))))

(define-library (scheme16 compat)
  (export string-ref-int code->string read-file gensym set-gensym-namespace! gensym-namespace flonum? flonum->string flonum->integer
          %and %or %xor %not %ashift %bytevector-slice->string %symbol-hash
          %string-append-multi %bytevector-copy! %jit-execute-module
          get-symbol-lineage register-symbol-lineage!
          set-current-read-filename! get-current-read-filename
          fl+ fl- fl* fl/ fl= fl< fl> fl<= fl>=)
  (import (scheme base)
          (scheme file)
          (scheme read)
          (scheme16 ast-utils))
  (cond-expand
    (gauche
     (import (gauche base))
     (begin
       (define (%and a b) (logand a b))
       (define (%or a b) (logior a b))
       (define (%xor a b) (logxor a b))
       (define (%not a) (lognot a))
       (define (%ashift a b) (ash a b))
       (define (%symbol-hash sym) (symbol-hash sym))
       (define (flonum->integer x) (exact (truncate x))))))
  (begin
    (define (%jit-execute-module text-bv rodata-bv data-bv sym-list reloc-list)
      (cond-expand
        (gauche
         (error "%jit-execute-module requires native scheme16 binary"))
        (else
         (%foreign-call "scheme_jit_execute_module"
                        '(scheme-val scheme-val scheme-val scheme-val scheme-val)
                        'scheme-val
                        text-bv rodata-bv data-bv sym-list reloc-list))))

    (define compat-mutex
      (cond-expand
        (gauche #f)
        (else (sys-mutex-make))))

    (define symbol-lineage-table (make-vector 256 '()))

    (define (register-symbol-lineage! sym orig-name)
      (cond-expand
        (gauche
         (let* ((h (modulo (abs (%symbol-hash sym)) 256))
                (bucket (vector-ref symbol-lineage-table h)))
           (vector-set! symbol-lineage-table h (cons (cons sym orig-name) bucket))))
        (else
         (sys-mutex-lock! compat-mutex)
         (let* ((h (modulo (abs (%symbol-hash sym)) 256))
                (bucket (vector-ref symbol-lineage-table h)))
           (vector-set! symbol-lineage-table h (cons (cons sym orig-name) bucket)))
         (sys-mutex-unlock! compat-mutex))))

    (define (get-symbol-lineage sym)
      (cond-expand
        (gauche
         (let* ((h (modulo (abs (%symbol-hash sym)) 256))
                (bucket (vector-ref symbol-lineage-table h))
                (pair (assq sym bucket)))
           (if pair (cdr pair) (symbol->string sym))))
        (else
         (sys-mutex-lock! compat-mutex)
         (let* ((h (modulo (abs (%symbol-hash sym)) 256))
                (bucket (vector-ref symbol-lineage-table h))
                (pair (assq sym bucket))
                (res (if pair (cdr pair) (symbol->string sym))))
           (sys-mutex-unlock! compat-mutex)
           res))))

    (define (fl+ a b) (+ a b))
    (define (fl- a b) (- a b))
    (define (fl* a b) (* a b))
    (define (fl/ a b) (/ a b))
    (define (fl= a b) (= a b))
    (define (fl< a b) (< a b))
    (define (fl> a b) (> a b))
    (define (fl<= a b) (<= a b))
    (define (fl>= a b) (>= a b))
    (define (flonum? x)
      (and (number? x) (not (exact? x))))
    (define (flonum->string x)
      (number->string x))
    (define (string-ref-int str idx)
      (char->integer (string-ref str idx)))
    (define (code->string code)
      (string (integer->char code)))

    (define (read-file filepath)
      (set-current-read-filename! filepath)
      (cond-expand
        (gauche
         (with-input-from-file filepath
           (lambda ()
             (letrec ((loop (lambda ()
                              (let ((datum (read)))
                                (if (eof-object? datum)
                                    '()
                                    (cons datum (loop)))))))
               (loop)))))
        (else
         (let* ((p (open-input-file filepath))
                (p-port (make-peekable-port p)))
           (letrec ((loop (lambda ()
                            (let ((datum (read p-port)))
                              (if (eof-object? datum)
                                  (begin
                                    (close-input-port p)
                                    (set-current-read-filename! #f)
                                    '())
                                  (cons datum (loop)))))))
             (loop))))))

    (define gensym-counter (cons 0 '()))
    (define gensym-namespace-sym (cons #f '()))
    (define gensym-namespace-prefix (cons "g16_" '()))
    (define (gensym-namespace)
      (car gensym-namespace-sym))
    (define (set-gensym-namespace! ns)
      (let ((raw-str (cond
                       ((not ns) "")
                       ((symbol? ns) (symbol->string ns))
                       ((string? ns) ns)
                       (else ""))))
        (set-car! gensym-namespace-sym (if (string? ns) (string->symbol ns) ns))
        (set-car! gensym-namespace-prefix
                  (if (string=? raw-str "")
                      "g16_"
                      (string-append "g16_" raw-str "_")))
        (cond-expand
          (gauche #f)
          (else
           (%foreign-call "scheme_set_gensym_namespace" '(string) 'void raw-str)))))
    (define (gensym . opt-prefix)
      (let ((sym
             (cond-expand
               (gauche
                (let* ((c (car gensym-counter))
                       (_ (set-car! gensym-counter (+ c 1))))
                  (string->symbol (string-append (car gensym-namespace-prefix) (number->string c)))))
               (else
                (sys-mutex-lock! compat-mutex)
                (let* ((c (car gensym-counter))
                       (_ (set-car! gensym-counter (+ c 1)))
                       (s (string->symbol (string-append (car gensym-namespace-prefix) (number->string c)))))
                  (sys-mutex-unlock! compat-mutex)
                  s)))))
        (if (not (null? opt-prefix))
            (register-symbol-lineage! sym (car opt-prefix))
            #f)
        sym))

    (define (%string-append-multi lst)
      (apply string-append lst))

    (define (%bytevector-copy! to at from start end)
      (bytevector-copy! to at from start end))

    (define (%bytevector-slice->string bv start end)
      (letrec ((loop (lambda (s e)
                       (let ((len (- e s)))
                         (cond
                           ((<= len 0) "")
                           ((= len 1) (code->string (bytevector-u8-ref bv s)))
                           (else
                            (let ((mid (+ s (quotient len 2))))
                              (string-append (loop s mid) (loop mid e)))))))))
        (loop start end)))))

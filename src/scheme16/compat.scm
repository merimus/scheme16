(define-library (scheme16 compat)
  (export string-ref-int code->string read-file gensym set-gensym-namespace! gensym-namespace flonum? flonum->string flonum->integer
          %and %or %xor %not %ashift %bytevector-slice->string %symbol-hash
          %string-append-multi %bytevector-copy! %jit-execute-module
          get-symbol-lineage register-symbol-lineage! clear-symbol-lineage!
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
    (define (%jit-str-hash s)
      (let ((len (string-length s)))
        (let loop ((i 0) (h 5381))
          (if (= i len)
              (%and h 255)
              (loop (+ i 1) (%and (+ (* h 33) (char->integer (string-ref s i))) #xFFFFFFFF))))))

    (define (%jit-sym-lookup buckets name)
      (let ((b (vector-ref buckets (%jit-str-hash name))))
        (let loop ((cur b))
          (if (null? cur)
              #f
              (if (string=? (car (car cur)) name)
                  (car cur)
                  (loop (cdr cur)))))))

    (define (%jit-bv-write-s32-le! bv off val)
      (if (or (< val -2147483648) (> val 2147483647))
          (error "JIT Error: 32-bit relocation overflow" val)
          (begin
            (bytevector-u8-set! bv off (%and val #xFF))
            (bytevector-u8-set! bv (+ off 1) (%and (%ashift val -8) #xFF))
            (bytevector-u8-set! bv (+ off 2) (%and (%ashift val -16) #xFF))
            (bytevector-u8-set! bv (+ off 3) (%and (%ashift val -24) #xFF)))))

    (define (%jit-bv-write-u64-le! bv off val)
      (bytevector-u8-set! bv off (%and val #xFF))
      (bytevector-u8-set! bv (+ off 1) (%and (%ashift val -8) #xFF))
      (bytevector-u8-set! bv (+ off 2) (%and (%ashift val -16) #xFF))
      (bytevector-u8-set! bv (+ off 3) (%and (%ashift val -24) #xFF))
      (bytevector-u8-set! bv (+ off 4) (%and (%ashift val -32) #xFF))
      (bytevector-u8-set! bv (+ off 5) (%and (%ashift val -40) #xFF))
      (bytevector-u8-set! bv (+ off 6) (%and (%ashift val -48) #xFF))
      (bytevector-u8-set! bv (+ off 7) (%and (%ashift val -56) #xFF)))

    (define (%jit-execute-module text-bv rodata-bv data-bv sym-list reloc-list)
      (cond-expand
        (gauche
         (error "%jit-execute-module requires native scheme16 binary"))
        (else
         (let* ((text-len (bytevector-length text-bv))
                (rodata-len (bytevector-length rodata-bv))
                (data-len (bytevector-length data-bv))
                (num-relocs (length reloc-list))
                (plt-max-size (* (+ num-relocs 1) 8))
                (got-max-size (* (+ num-relocs 1) 8))
                (align8 (lambda (n) (%and (+ n 7) (%not 7))))
                (align-page (lambda (n) (* (quotient (+ n 4095) 4096) 4096)))
                (text-aligned (align8 text-len))
                (text-total (align-page (+ text-len plt-max-size)))
                (rodata-aligned (align8 rodata-len))
                (got-offset-in-rodata rodata-aligned)
                (rodata-total (align8 (+ rodata-aligned got-max-size)))
                (data-aligned (align8 data-len))
                (data-total (align-page (+ rodata-total data-aligned)))
                (region (%foreign-call "scheme_jit_alloc_region"
                                       '(scheme-val scheme-val)
                                       'scheme-val
                                       text-total data-total))
                (text-base region)
                (rodata-base (+ region text-total))
                (data-base (+ rodata-base rodata-total))
                (text-full-bv (make-bytevector (+ text-aligned plt-max-size) 0))
                (rodata-full-bv (make-bytevector (max rodata-total 8) 0))
                (data-full-bv (make-bytevector (max data-aligned 8) 0))
                (sym-buckets (make-vector 256 '()))
                (next-plt-off-box (cons text-aligned '()))
                (next-got-off-box (cons got-offset-in-rodata '())))
           (%bytevector-copy! text-full-bv 0 text-bv 0 text-len)
           (%bytevector-copy! rodata-full-bv 0 rodata-bv 0 rodata-len)
           (%bytevector-copy! data-full-bv 0 data-bv 0 data-len)
           (for-each
            (lambda (entry)
              (let* ((name (car entry))
                     (sec-idx (cadr entry))
                     (offset (caddr entry))
                     (base (if (= sec-idx 1) text-base (if (= sec-idx 2) rodata-base data-base)))
                     (addr (+ base offset))
                     (h (%jit-str-hash name)))
                (vector-set! sym-buckets h (cons (cons name addr) (vector-ref sym-buckets h)))))
            sym-list)
           (for-each
            (lambda (reloc)
              (let* ((sec-idx (car reloc))
                     (offset (cadr reloc))
                     (sym-name (caddr reloc))
                     (type-code (car (cdr (cdr (cdr reloc)))))
                     (addend (car (cdr (cdr (cdr (cdr reloc))))))
                     (target-bv (if (= sec-idx 1) text-full-bv (if (= sec-idx 2) rodata-full-bv data-full-bv)))
                     (sec-base (if (= sec-idx 1) text-base (if (= sec-idx 2) rodata-base data-base)))
                     (patch-addr (+ sec-base offset))
                     (local-pair (%jit-sym-lookup sym-buckets sym-name)))
                (cond
                  ((= type-code 1)
                   (let ((target (if local-pair
                                     (cdr local-pair)
                                     (%foreign-call "scheme_jit_resolve_symbol" '(scheme-val) 'scheme-val sym-name))))
                     (%jit-bv-write-u64-le! target-bv offset (+ target addend))))
                  ((= type-code 2)
                   (let ((target (if local-pair
                                     (cdr local-pair)
                                     (%foreign-call "scheme_jit_resolve_symbol" '(scheme-val) 'scheme-val sym-name))))
                     (%jit-bv-write-s32-le! target-bv offset (- (+ target addend) patch-addr))))
                  ((= type-code 4)
                   (if local-pair
                       (%jit-bv-write-s32-le! target-bv offset (- (+ (cdr local-pair) addend) patch-addr))
                       (let* ((got-off (car next-got-off-box))
                              (_ (set-car! next-got-off-box (+ got-off 8)))
                              (got-addr (+ rodata-base got-off))
                              (ext-addr (%foreign-call "scheme_jit_resolve_symbol" '(scheme-val) 'scheme-val sym-name))
                              (plt-off (car next-plt-off-box))
                              (_ (set-car! next-plt-off-box (+ plt-off 8)))
                              (plt-addr (+ text-base plt-off)))
                         (%jit-bv-write-u64-le! rodata-full-bv got-off ext-addr)
                         (bytevector-u8-set! text-full-bv plt-off #xFF)
                         (bytevector-u8-set! text-full-bv (+ plt-off 1) #x25)
                         (%jit-bv-write-s32-le! text-full-bv (+ plt-off 2) (- got-addr (+ plt-addr 6)))
                         (bytevector-u8-set! text-full-bv (+ plt-off 6) #x90)
                         (bytevector-u8-set! text-full-bv (+ plt-off 7) #x90)
                         (%jit-bv-write-s32-le! target-bv offset (- (+ plt-addr addend) patch-addr)))))
                  ((= type-code 9)
                   (let* ((got-off (car next-got-off-box))
                          (_ (set-car! next-got-off-box (+ got-off 8)))
                          (got-addr (+ rodata-base got-off))
                          (target (if local-pair
                                      (cdr local-pair)
                                      (%foreign-call "scheme_jit_resolve_symbol" '(scheme-val) 'scheme-val sym-name))))
                     (%jit-bv-write-u64-le! rodata-full-bv got-off target)
                     (%jit-bv-write-s32-le! target-bv offset (- (+ got-addr addend) patch-addr))))
                  ((= type-code 22)
                   (let* ((got-off (car next-got-off-box))
                          (_ (set-car! next-got-off-box (+ got-off 8)))
                          (got-addr (+ rodata-base got-off))
                          (tpoff (%foreign-call "scheme_jit_resolve_tls_tpoff" '(scheme-val) 'scheme-val sym-name)))
                     (%jit-bv-write-u64-le! rodata-full-bv got-off tpoff)
                     (%jit-bv-write-s32-le! target-bv offset (- (+ got-addr addend) patch-addr))))
                  (else
                   (error "JIT Error: Unsupported relocation type" type-code sym-name)))))
            reloc-list)
           (let* ((entry-pair (%jit-sym-lookup sym-buckets "scheme_entry"))
                  (_ (if (not entry-pair) (error "JIT Error: scheme_entry symbol not found") #f))
                  (sm-pair (%jit-sym-lookup sym-buckets "scheme_stackmaps"))
                  (cm-pair (%jit-sym-lookup sym-buckets "scheme_closure_maps"))
                  (gr-pair (%jit-sym-lookup sym-buckets "scheme_global_roots"))
                  (meta-vec (vector region
                                    text-total
                                    rodata-total
                                    data-total
                                    (cdr entry-pair)
                                    (if sm-pair (cdr sm-pair) 0)
                                    (if cm-pair (cdr cm-pair) 0)
                                    (if gr-pair (cdr gr-pair) 0)
                                    (if sm-pair 1 0))))
             (%foreign-call "scheme_jit_run_linked_image"
                            '(scheme-val scheme-val scheme-val scheme-val)
                            'scheme-val
                            text-full-bv rodata-full-bv data-full-bv meta-vec))))))

    (define symbol-lineage-table (make-vector 256 '()))

    (define (register-symbol-lineage! sym orig-name)
      (let* ((h (modulo (abs (%symbol-hash sym)) 256))
             (bucket (vector-ref symbol-lineage-table h)))
        (vector-set! symbol-lineage-table h (cons (cons sym orig-name) bucket))))

    (define (get-symbol-lineage sym)
      (let* ((h (modulo (abs (%symbol-hash sym)) 256))
             (bucket (vector-ref symbol-lineage-table h))
             (pair (assq sym bucket)))
        (if pair (cdr pair) (symbol->string sym))))

    (define (clear-symbol-lineage!)
      (let loop ((i 0))
        (if (< i 256)
            (begin
              (vector-set! symbol-lineage-table i '())
              (loop (+ i 1)))
            #f)))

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
         (let ((p (open-input-file filepath)))
           (if (not p)
               #f
               (let ((p-port (make-peekable-port p)))
                 (letrec ((loop (lambda ()
                                  (let ((datum (read p-port)))
                                    (if (eof-object? datum)
                                        (begin
                                          (close-input-port p)
                                          (set-current-read-filename! #f)
                                          '())
                                        (cons datum (loop)))))))
                   (loop))))))))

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
      (let* ((c (car gensym-counter))
             (_ (set-car! gensym-counter (+ c 1)))
             (sym (string->symbol (string-append (car gensym-namespace-prefix) (number->string c)))))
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

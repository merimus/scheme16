(define-library (scheme16 primitives)
  (export primitive-procedure-arity
          primitive-procedure?
          core-syntax-keyword?
          syntax-keyword?
          parse-primitive?
          direct-call-operator?
          library-primitive?
          prims-arity-0
          prims-arity-1
          prims-arity-2
          prims-arity-3
          prims-arity-4
          prims-arity-5
          prims-parse)
  (import (scheme base))
  (begin
    (define prims-arity-0
      '(void gensym collect-garbage %eof-object %current-second %current-jiffy
        command-line sys-thread-yield! sys-get-active-winds sys-mutex-make
        sys-condvar-make trigger-stackmap-dump halt
        cpu-pause! cpu-pause cpu-mfence! cpu-mfence cpu-sfence! cpu-lfence!
        cpu-cli! cpu-sti! cpu-read-flags cpu-flags cpu-interrupts-enabled?
        cpu-read-cr2 cpu-read-cr3 cpu-swapgs! cpu-rdtsc ptr-read-rbp
        ptr-null))

    (define prims-arity-1
      '(add1 sub1 car cdr integer? char? boolean? symbol? pair? null? string? procedure?
        symbol->string %symbol-hash symbol-hash string->symbol string-length vector-length
        char->integer integer->char raise vector? bytevector? bytevector-length code->string
        file-exists? delete-file flonum? integer->flonum flonum->integer %heap-ptr? %heap-tag
        %object-address %sin %cos %tan %asin %acos %atan %log %exp %sqrt %nan? %infinite?
        %finite? %not %string-append-multi %bignum? %bignum-sign %bignum-length
        %register-bignum-handler! sys-close sys-exit sys-thread-make sys-thread-start!
        sys-thread-join! sys-mutex-lock! sys-mutex-unlock! sys-mutex-destroy!
        sys-condvar-signal! sys-condvar-broadcast! sys-condvar-destroy! sys-set-active-winds!
        get-environment-variable call/cc call-with-current-continuation %primitive-call/cc
        call/dc call-with-downward-continuation %primitive-call/dc list->vector inb inw inl
        cpu-write-cr3! cpu-invlpg! cpu-rdmsr cpu-xgetbv inline-asm inline-asm-out
        gs-read-u32 gs-read-u64 bswap16 bswap32 bswap64 ctz64 clz64
        ptr-null? ptr->fixnum fixnum->ptr object->raw-ptr raw-ptr->object u64-not c-pointer->raw-ptr
        cpu-restore-flags! raw-zero-page!))

    (define prims-arity-2
      '(%bin+ %bin- %bin* %bin= %bin< %bin> %bin<= %bin>= cons eq? set-car! set-cdr!
        quotient remainder modulo fl+ fl- fl* fl/ fl= fl< fl> fl<= fl>=
        allocate-raw-nursery-object string-ref-int vector-ref bytevector-u8-ref
        %string-append %bignum-make %bignum-ref %heap-ref %atan2 %and %or %xor
        %ashift sys-condvar-wait! with-exception-handler outb outw outl atomic-load cpu-wrmsr!
        ptr+ ptr- ptr-diff u64+ u64- u64* u64-and u64-or u64-xor u64-shift-left u64-shift-right
        ptr=? ptr<? ptr<=? ptr>? ptr>=? u64=? u64<? u64<=? u64>? u64>=?
        ptr-read-u64 ptr-read-u8 ptr-read-u16 ptr-read-u32
        ptr-read-s8 ptr-read-s16 ptr-read-s32
        raw-ptr-read-u64 raw-ptr-read-u8 raw-ptr-read-u16 raw-ptr-read-u32
        raw-ptr-read-s8 raw-ptr-read-s16 raw-ptr-read-s32 raw-copy-page!
        gs-write-u32! gs-write-u64! gs-add-u32! gs-add-u64! gs-xchg-u32! inline-asm-1
        atomic-raw-load-u32 atomic-raw-load-s32 atomic-raw-load-u64
        %declare))

    (define prims-arity-3
      '(vector-set! bytevector-u8-set! %heap-set! string-set-int! %bytevector-slice->string
        %bignum-set! sys-open atomic-store! atomic-fetch-add!
        atomic-raw-store-u32! atomic-raw-store-u64!
        atomic-raw-fetch-add-u32! atomic-raw-fetch-add-s32! atomic-raw-fetch-add-u64!
        atomic-raw-xchg-u32! atomic-raw-xchg-u64!
        ptr-write-u64! ptr-write-u8! ptr-write-u16! ptr-write-u32!
        raw-ptr-write-u64! raw-ptr-write-u8! raw-ptr-write-u16! raw-ptr-write-u32!
        raw-memcpy! raw-memset! raw-memmove! cpu-cpuid-reg inline-asm-2))

    (define prims-arity-4
      '(sys-read sys-write atomic-cas!
        atomic-raw-cas-u32! atomic-raw-cas-s32! atomic-raw-cas-u64!))

    (define prims-arity-5
      '(%bytevector-copy!))

    (define core-syntax-keywords
      '(begin let letrec if lambda set! quote quasiquote unquote unquote-splicing Program %foreign-call %foreign-call-leaf %allow-alloc %no-alloc %no-preempt %static-buffer-addr %static-incbin-addr %static-addr))

    (define macro-syntax-keywords
      '(cond and or let* guard define-record-type let-values let*-values parameterize
        case when unless else => define-foreign define-foreign-leaf define-kernel-struct define-c-export
        define-static-buffer define-static-incbin static-symbol-addr
        declare export-c-symbol critical-section without-preemption with-interrupts-disabled with-spinlock with-spinlock-irqsave
        allow-alloc without-allocations))

    ;; Extra operators that can be called directly as App in closure conversion
    (define direct-call-extra-operators
      '(+ - * = < > <= >= make-vector make-bytevector string-append code-color
        string-ref guard append))

    (define (primitive-procedure-arity sym)
      (cond
        ((memq sym prims-arity-0) 0)
        ((memq sym prims-arity-1) 1)
        ((memq sym prims-arity-2) 2)
        ((memq sym prims-arity-3) 3)
        ((memq sym prims-arity-4) 4)
        ((memq sym prims-arity-5) 5)
        (else #f)))

    (define (primitive-procedure? sym)
      (if (or (primitive-procedure-arity sym)
              (eq? sym 'error))
          #t
          #f))

    (define (core-syntax-keyword? sym)
      (if (memq sym core-syntax-keywords) #t #f))

    (define (syntax-keyword? sym)
      (if (or (memq sym core-syntax-keywords)
              (memq sym macro-syntax-keywords))
          #t
          #f))

    (define (parse-primitive? sym)
      (if (or (primitive-procedure? sym)
              (core-syntax-keyword? sym))
          #t
          #f))

    (define (direct-call-operator? sym)
      (if (or (primitive-procedure? sym)
              (memq sym direct-call-extra-operators))
          #t
          #f))

    ;; Symbols recognized as system primitives during library bundling and export resolution.
    ;; Note: Procedures implemented in (scheme base) like /, make-vector, make-bytevector,
    ;; string-ref, string-set!, write-char-int are intentionally excluded so they get properly
    ;; prefixed (lib_scheme_base_*) and resolved by the library bundler.
    (define library-primitives-list
      '(begin add1 sub1 + - let letrec if = < > * <= >= cons car cdr set-car! set-cdr!
        lambda trigger-stackmap-dump eq? integer? char? boolean? symbol? pair? null?
        string? procedure? error quote gensym symbol->string %symbol-hash symbol-hash
        string->symbol string-length string-ref-int string-set-int! char->integer void
        integer->char with-exception-handler raise collect-garbage vector? vector-length
        vector-ref vector-set! bytevector? bytevector-length bytevector-u8-ref bytevector-u8-set!
        string-append %string-append %string-append-multi %bytevector-copy! code->string
        %bytevector-slice->string command-line get-environment-variable file-exists? delete-file
        call/cc call-with-current-continuation %primitive-call/cc
        call/dc call-with-downward-continuation %primitive-call/dc
        fl+ fl- fl* fl/ fl= fl< fl> fl<= fl>= flonum? integer->flonum flonum->integer
        allocate-raw-nursery-object quotient remainder modulo %heap-ref %heap-set! %heap-ptr?
        %heap-tag %object-address %eof-object %sin %cos %tan %asin %acos %atan %atan2 %log
        %exp %sqrt %nan? %infinite? %finite? %current-second %current-jiffy cond and or let*
        guard define-record-type let-values let*-values parameterize case when unless
        quasiquote unquote unquote-splicing append list->vector else => %and %or %xor %not
        %ashift %bignum? %bignum-make %bignum-ref %bignum-set! %bignum-sign %bignum-length
        %register-bignum-handler! sys-open sys-read sys-write sys-close sys-exit
        sys-thread-make sys-thread-start! sys-thread-yield! sys-thread-join! sys-mutex-make
        sys-mutex-lock! sys-mutex-unlock! sys-mutex-destroy! sys-condvar-make sys-condvar-wait!
        sys-condvar-signal! sys-condvar-broadcast! sys-condvar-destroy! sys-get-active-winds
        sys-set-active-winds! define-foreign define-foreign-leaf define-kernel-struct %foreign-call %foreign-call-leaf outb inb halt
        inw inl outw outl cpu-read-cr2 cpu-read-cr3 cpu-write-cr3! cpu-invlpg! cpu-swapgs! cpu-rdmsr cpu-wrmsr! cpu-rdtsc cpu-xgetbv cpu-cpuid-reg ptr-read-rbp inline-asm inline-asm-1 inline-asm-2 inline-asm-out
        gs-read-u32 gs-read-u64 gs-write-u32! gs-write-u64! gs-add-u32! gs-add-u64! gs-xchg-u32! bswap16 bswap32 bswap64 ctz64 clz64
        cpu-pause! cpu-pause cpu-mfence! cpu-mfence cpu-sfence! cpu-lfence!
        cpu-cli! cpu-sti! cpu-read-flags cpu-flags cpu-interrupts-enabled? cpu-restore-flags!
        %declare declare export-c-symbol define-c-export critical-section without-preemption with-interrupts-disabled with-spinlock with-spinlock-irqsave
        define-static-buffer define-static-incbin static-symbol-addr %static-buffer-addr %static-incbin-addr %static-addr
        %allow-alloc %no-alloc %no-preempt allow-alloc without-allocations
        atomic-load atomic-store! atomic-fetch-add! atomic-cas!
        atomic-raw-load-u32 atomic-raw-load-s32 atomic-raw-load-u64
        atomic-raw-store-u32! atomic-raw-store-u64!
        atomic-raw-fetch-add-u32! atomic-raw-fetch-add-s32! atomic-raw-fetch-add-u64!
        atomic-raw-xchg-u32! atomic-raw-xchg-u64!
        atomic-raw-cas-u32! atomic-raw-cas-s32! atomic-raw-cas-u64!
        ptr-null ptr-null? ptr->fixnum fixnum->ptr object->raw-ptr raw-ptr->object u64-not c-pointer->raw-ptr
        ptr+ ptr- ptr-diff u64+ u64- u64* u64-and u64-or u64-xor u64-shift-left u64-shift-right
        ptr=? ptr<? ptr<=? ptr>? ptr>=? u64=? u64<? u64<=? u64>? u64>=?
        ptr-read-u64 ptr-read-u8 ptr-read-u16 ptr-read-u32 ptr-read-s8 ptr-read-s16 ptr-read-s32
        ptr-write-u64! ptr-write-u8! ptr-write-u16! ptr-write-u32!
        raw-ptr-read-u64 raw-ptr-read-u8 raw-ptr-read-u16 raw-ptr-read-u32 raw-ptr-read-s8 raw-ptr-read-s16 raw-ptr-read-s32
        raw-ptr-write-u64! raw-ptr-write-u8! raw-ptr-write-u16! raw-ptr-write-u32!
        raw-memcpy! raw-memset! raw-memmove! raw-zero-page! raw-copy-page!))

    (define (library-primitive? sym)
      (if (memq sym library-primitives-list) #t #f))

    (define prims-parse
      (append prims-arity-0
              prims-arity-1
              prims-arity-2
              prims-arity-3
              prims-arity-4
              prims-arity-5
              core-syntax-keywords
              '(error)))
  ))

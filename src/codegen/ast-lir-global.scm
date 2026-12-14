;;; Top-Level Program & Global Variable LIR Lowering
    (define (dbg-name->dwarf-directives dbg ctx)
      (let ((info (extract-dwarf-loc dbg)))
        (if info
            (let* ((file (car info))
                   (line (cadr info))
                   (col (caddr info))
                   (file-id (get-file-id file ctx)))
              (list (list 'file file-id file)
                    (list 'loc file-id line col)))
            '())))

    (define app-error-counter 0)
    (define (next-app-error-id!)
      (set! app-error-counter (+ app-error-counter 1))
      app-error-counter)

    (define global-var-types-ht (make-hash-table eq?))
    (define global-captured-vars '())
    (define global-captured-vars-ht (make-hash-table eq?))
    (define global-join-point-fvs '())
    (define global-join-point-fvs-ht (make-hash-table eq?))
    (define unboxing-enabled? #f)

    (define safe-point-free-prims
      '(%bin+ %bin- %bin* %bin= %bin< %bin> %bin<= %bin>= add1 sub1
        car cdr set-car! set-cdr! 
        vector-ref vector-set! bytevector-u8-ref bytevector-u8-set!
        bitwise-and bitwise-ior bitwise-xor bitwise-not))

    (define safe-point-free-tags
      '(Plus Minus Times Divide Quotient Remainder Modulo
        Eq Lt Gt Le Ge Equal Less Greater LessEqual GreaterEqual
        IntegerP SymbolP BooleanP CharP NullP
        Car Cdr SetCar SetCdr
        VectorRef VectorSet
        BitwiseAnd BitwiseOr BitwiseXor BitwiseNot
        ShiftLeft ShiftRight
        FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual))

    (define arithmetic-operators
      '(Plus Minus Times Divide Quotient Remainder Modulo
        BitwiseAnd BitwiseOr BitwiseXor BitwiseNot
        ShiftLeft ShiftRight))

    (define (variable-raw-ptr? var)
      (let ((t (hash-table-ref/default global-var-types-ht var #f)))
        (and t (type-equal? t type-raw-ptr))))

    (define (variable-escapes? var)
      (hash-table-ref/default global-captured-vars-ht var #f))

    (define (variable-used-in-join-point? var)
      (hash-table-ref/default global-join-point-fvs-ht var #f))

    (define (variable-unboxed-fixnum? var)
      (and unboxing-enabled?
           (not (variable-escapes? var))
           (let ((t (hash-table-ref/default global-var-types-ht var #f)))
             (and t (type-equal? t type-fixnum)))))

    (define (variable-unboxed-flonum? var)
      (and (not (variable-escapes? var))
           (let ((t (hash-table-ref/default global-var-types-ht var #f)))
             (and t (type-equal? t type-flonum)))))

    (define (flonum-ast-expr? expr)
      (if (not (pair? expr))
          #f
          (let ((tag (car expr)))
            (cond
              ((eq? tag 'Flonum) #t)
              ((memq tag '(FlPlus FlMinus FlTimes FlDiv IntegerToFlonum Sqrt Sin Cos Tan Asin Acos Atan Exp Log))
               #t)
              ((eq? tag 'Let)
               (flonum-ast-expr? (caddr expr)))
              ((eq? tag 'If)
               (and (flonum-ast-expr? (caddr expr))
                    (flonum-ast-expr? (cadddr expr))))
              ((eq? tag 'Var)
               (variable-unboxed-flonum? (cadr expr)))
              (else #f)))))

    (define (flonum-atomic-expr? expr)
      (if (not (pair? expr))
          #t
          (let ((tag (car expr)))
            (or (eq? tag 'Flonum)
                (eq? tag 'Var)
                (eq? tag 'Int)))))

    (define (let-unboxed-flonum-var? b)
      (and (not (variable-escapes? (car b)))
           (or (variable-unboxed-flonum? (car b))
               (flonum-ast-expr? (cadr b)))))

    (define (let-unboxed-var? b)
      (or (variable-unboxed-fixnum? (car b))
          (and (not (variable-escapes? (car b)))
               (variable-raw-ptr? (car b)))
          (let-unboxed-flonum-var? b)))

    (define (variable-unboxed? var)
      (and (not (variable-escapes? var))
           (let ((t (hash-table-ref/default global-var-types-ht var #f)))
             (and (integer? t)
                  (> t 0)
                  (or (type-equal? t type-fixnum)
                      (type-equal? t type-boolean)
                      (type-equal? t type-char)
                      (type-equal? t type-null)
                      (type-equal? t type-raw-ptr))))))

    (define (has-flonum-safe-point? ast)
      (cond
        ((not (pair? ast)) #f)
        (else
         (let ((tag (car ast)))
           (cond
             ((memq tag '(Var Int Bool Char Null Void LitSym LitStr Flonum)) #f)
             ((memq tag '(FlPlus FlMinus FlTimes FlDiv))
              (or (has-flonum-safe-point? (cadr ast))
                  (has-flonum-safe-point? (caddr ast))))
             ((eq? tag 'IntegerToFlonum)
              (has-flonum-safe-point? (cadr ast)))
             ((eq? tag 'If)
              (or (has-safe-point? (cadr ast))
                  (has-flonum-safe-point? (caddr ast))
                  (has-flonum-safe-point? (cadddr ast))))
             ((eq? tag 'Let)
              (let ((bindings (cadr ast))
                    (body (caddr ast)))
                (or (any (lambda (b)
                           (if (let-unboxed-flonum-var? b)
                               (has-flonum-safe-point? (cadr b))
                               (has-safe-point? (cadr b))))
                         bindings)
                    (has-flonum-safe-point? body))))
             ((eq? tag 'JoinLabel)
              (has-flonum-safe-point? (cadddr ast)))
             ((eq? tag 'Jump)
              (any has-flonum-safe-point? (caddr ast)))
             ((eq? tag 'Letrec)
              (let ((bindings (cadr ast))
                    (body (caddr ast)))
                (or (any (lambda (b)
                           (if (and (pair? (cadr b)) (eq? (car (cadr b)) 'JoinLabel))
                               (has-flonum-safe-point? (cadr b))
                               (if (let-unboxed-flonum-var? b)
                                   (has-flonum-safe-point? (cadr b))
                                   (has-safe-point? (cadr b)))))
                         bindings)
                    (has-flonum-safe-point? body))))
             (else
              (has-safe-point? ast)))))))

    (define (has-safe-point? ast)
      (cond
        ((not (pair? ast)) #f)
        (else
         (let ((tag (car ast)))
           (cond
              ((memq tag '(Var Int Bool Char Null Void LitSym LitStr Flonum)) #f)
              ((memq tag '(FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual))
               (or (has-flonum-safe-point? (cadr ast))
                   (has-flonum-safe-point? (caddr ast))))
              ((memq tag '(FlPlus FlMinus FlTimes FlDiv IntegerToFlonum))
               ;; In a boxed context, flonum arithmetic calls allocate_flonum!
               #t)
              ((eq? tag 'If)
               (any has-safe-point? (cdr ast)))
              ((eq? tag 'Let)
               (let ((bindings (cadr ast))
                     (body (caddr ast)))
                 (or (any (lambda (b)
                            (if (let-unboxed-flonum-var? b)
                                (has-flonum-safe-point? (cadr b))
                                (has-safe-point? (cadr b))))
                          bindings)
                     (has-safe-point? body))))
              ((eq? tag 'JoinLabel)
               (has-safe-point? (cadddr ast)))
              ((eq? tag 'Letrec)
               (let ((bindings (cadr ast))
                     (body (caddr ast)))
                 (or (any (lambda (b)
                            (if (and (pair? (cadr b)) (eq? (car (cadr b)) 'JoinLabel))
                                (has-safe-point? (cadr b))
                                (if (let-unboxed-flonum-var? b)
                                    (has-flonum-safe-point? (cadr b))
                                    (has-safe-point? (cadr b)))))
                          bindings)
                     (has-safe-point? body))))
              ((eq? tag 'Jump)
               (any has-safe-point? (caddr ast)))
              ((eq? tag 'App)
               (let ((op (cadr ast))
                     (args (caddr ast)))
                  (if (and (eq? (car op) 'Var)
                           (memq (cadr op) safe-point-free-prims))
                      (any has-safe-point? args)
                      #t)))
              ((memq tag safe-point-free-tags)
               (any has-safe-point? (cdr ast)))
              (else #t))))))

    (define (contains-join-label? ast)
      (cond
        ((not (pair? ast)) #f)
        ((not (symbol? (car ast))) (any contains-join-label? ast))
        (else
         (let ((tag (car ast)))
           (cond
             ((eq? tag 'JoinLabel) #t)
             ((memq tag '(Let Letrec))
              (or (any (lambda (b) (contains-join-label? (cadr b))) (cadr ast))
                  (contains-join-label? (caddr ast))))
             ((memq tag '(Lambda LambdaRest LambdaLabel LambdaRestLabel Closure
                          Lit Quote LitSym LitStr Int Flonum Bool Char Null Void Var Gensym
                          StaticBufferAddr StaticIncbinAddr StaticAddr InlineAsm InlineAsmOut GlobalVar
                          CpuPause CpuMfence CpuSfence CpuLfence CpuCli CpuSti
                          CpuReadFlags CpuInterruptsEnabled CpuReadCr2 CpuReadCr3 CpuSwapgs))
              #f)
             (else
              (any contains-join-label? (cdr ast))))))))

    (define (register-symbol-literal! sym ctx)
      (let ((symbols-list (codegen-context-symbols-list ctx)))
        (let ((lbl (letrec ((loop (lambda (lst)
                                    (cond
                                      ((null? lst) #f)
                                      ((eq? (caar lst) sym) (cdar lst))
                                      (else (loop (cdr lst)))))))
                     (loop (car symbols-list)))))
          (if lbl
              lbl
              (let ((new-lbl (gensym)))
                (set-car! symbols-list (cons (cons sym new-lbl) (car symbols-list)))
                new-lbl)))))

    (define (register-global-variable! sym ctx)
      (let ((globals-list (codegen-context-globals-list ctx)))
        (let ((lbl (letrec ((loop (lambda (lst)
                                    (cond
                                      ((null? lst) #f)
                                      ((eq? (caar lst) sym) (cdar lst))
                                      (else (loop (cdr lst)))))))
                     (loop (car globals-list)))))
          (if lbl
              lbl
              (let ((new-lbl (if (codegen-context-separate-mode? ctx)
                                 (scheme-symbol->abi-label sym)
                                 (gensym))))
                (set-car! globals-list (cons (cons sym new-lbl) (car globals-list)))
                new-lbl)))))


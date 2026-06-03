(define-library (simplify)
  (export simplify-ast)
  (import (scheme base) (scheme cxr))
  (begin
    (define (zip-bindings vars vals)
      (if (null? vars)
          '()
          (cons (list (car vars) (car vals))
                (zip-bindings (cdr vars) (cdr vals)))))

    (define (simplify-flat-map proc lst)
      (if (null? lst) '() (append (proc (car lst)) (simplify-flat-map proc (cdr lst)))))

    (define (filter-mutated lst mutated)
      (cond
        ((null? lst) '())
        ((memq (car lst) mutated)
         (cons (car lst) (filter-mutated (cdr lst) mutated)))
        (else
         (filter-mutated (cdr lst) mutated))))

    (define (collect-mutated-vars ast)
      (cond
        ((not (pair? ast)) '())
        ((eq? (car ast) 'SetVar)
         (cons (cadr ast) (collect-mutated-vars (caddr ast))))
        ((eq? (car ast) 'Let)
         (append (simplify-flat-map (lambda (b) (collect-mutated-vars (cadr b))) (cadr ast))
                 (collect-mutated-vars (caddr ast))))
        ((eq? (car ast) 'Letrec)
         (append (simplify-flat-map (lambda (b) (collect-mutated-vars (cadr b))) (cadr ast))
                 (collect-mutated-vars (caddr ast))))
        ((eq? (car ast) 'Lambda)
         (collect-mutated-vars (caddr ast)))
        ((eq? (car ast) 'LambdaRest)
         (collect-mutated-vars (cadddr ast)))
        ((eq? (car ast) 'App)
         (append (collect-mutated-vars (cadr ast))
                 (simplify-flat-map collect-mutated-vars (caddr ast))))
        (else
         (simplify-flat-map collect-mutated-vars (cdr ast)))))

    (define (remove-all items lst)
      (cond
        ((null? lst) '())
        ((memq (car lst) items) (remove-all items (cdr lst)))
        (else (cons (car lst) (remove-all items (cdr lst))))))

    (define (box-convert ast boxed-vars)
      (cond
        ((not (pair? ast)) ast)
        (else
          (let ((tag (car ast)))
            (cond
              ((eq? tag 'Var)
               (let ((sym (cadr ast)))
                 (if (memq sym boxed-vars)
                     (list 'Car (list 'Var sym))
                     ast)))
              
              ((eq? tag 'SetVar)
               (let ((sym (cadr ast))
                     (val (box-convert (caddr ast) boxed-vars)))
                 (if (memq sym boxed-vars)
                     (list 'SetCar (list 'Var sym) val)
                     (error 'box-convert_unboxed_set! sym))))
              
              ((eq? tag 'Let)
               (let ((bindings (cadr ast))
                     (body (caddr ast)))
                 (let* ((vars (map (lambda (x) (car x)) bindings))
                        (mutated (collect-mutated-vars ast))
                        (new-boxed (filter-mutated vars mutated))
                        (remaining-boxed (remove-all vars boxed-vars))
                        (all-boxed (append new-boxed remaining-boxed)))
                   (list 'Let
                         (map (lambda (b)
                                (let ((var (car b))
                                      (val (box-convert (cadr b) boxed-vars)))
                                  (if (memq var new-boxed)
                                      (list var (list 'Cons val (list 'Null)))
                                      (list var val))))
                              bindings)
                         (box-convert body all-boxed)))))
              
              ((eq? tag 'Letrec)
               (let ((bindings (cadr ast))
                     (body (caddr ast)))
                 (let* ((vars (map (lambda (x) (car x)) bindings))
                        (mutated (collect-mutated-vars ast))
                        (new-boxed (filter-mutated vars mutated))
                        (remaining-boxed (remove-all vars boxed-vars))
                        (all-boxed (append new-boxed remaining-boxed)))
                   (list 'Letrec
                         (map (lambda (b)
                                (let ((var (car b))
                                      (val (box-convert (cadr b) all-boxed)))
                                  (if (memq var new-boxed)
                                      (list var (list 'Cons val (list 'Null)))
                                      (list var val))))
                              bindings)
                         (box-convert body all-boxed)))))
              
              ((eq? tag 'Lambda)
               (let ((args (cadr ast))
                     (body (caddr ast)))
                 (let* ((mutated (collect-mutated-vars body))
                        (new-boxed (filter-mutated args mutated))
                        (remaining-boxed (remove-all args boxed-vars))
                        (all-boxed (append new-boxed remaining-boxed)))
                   (if (null? new-boxed)
                       (list 'Lambda args (box-convert body remaining-boxed))
                       (let ((box-bindings (simplify-flat-map (lambda (arg)
                                                                (if (memq arg new-boxed)
                                                                    (list (list arg (list 'Cons (list 'Var arg) (list 'Null))))
                                                                    '()))
                                                              args)))
                         (list 'Lambda args
                               (list 'Let box-bindings (box-convert body all-boxed))))))))
              
              ((eq? tag 'LambdaRest)
               (let ((fixed-args (cadr ast))
                     (rest-arg (caddr ast))
                     (body (cadddr ast)))
                 (let* ((all-args (append fixed-args (list rest-arg)))
                        (mutated (collect-mutated-vars body))
                        (new-boxed (filter-mutated all-args mutated))
                        (remaining-boxed (remove-all all-args boxed-vars))
                        (all-boxed (append new-boxed remaining-boxed)))
                   (if (null? new-boxed)
                       (list 'LambdaRest fixed-args rest-arg (box-convert body remaining-boxed))
                       (let ((box-bindings (simplify-flat-map (lambda (arg)
                                                                (if (memq arg new-boxed)
                                                                    (list (list arg (list 'Cons (list 'Var arg) (list 'Null))))
                                                                    '()))
                                                              all-args)))
                         (list 'LambdaRest fixed-args rest-arg
                               (list 'Let box-bindings (box-convert body all-boxed))))))))
              
              ((eq? tag 'App)
               (list 'App
                     (box-convert (cadr ast) boxed-vars)
                     (map (lambda (x) (box-convert x boxed-vars)) (caddr ast))))
              
              (else
               (cons tag (map (lambda (x) (box-convert x boxed-vars)) (cdr ast)))))))))

    (define (simplify-rec ast)
      (cond
        ((not (pair? ast)) ast)
        (else
         (let ((tag (car ast)))
           (cond
             ;; Immediate values (leaf nodes)
             ((memq tag '(Int Flonum Bool LitStr Var Null LitSym Void CommandLine CurrentOutputPort CurrentInputPort Gensym TriggerStackmapDump CollectGarbage ReadDatum CurrentSecond CurrentJiffy))
              ast)
             
             ;; Unary operations
             ((memq tag '(Add1 Sub1 Car Cdr ReadFile CodeToString FlonumP IntegerToFlonum CallCC Raise IntegerP BooleanP SymbolP PairP StringP ProcedureP NullP Display SymbolToString StringToSymbol StringLength VectorP VectorLength BytevectorP CharToInteger OpenInputFile OpenOutputFile ClosePort ReadChar PortP EofObjectP FlonumToInteger RationalP RealP ComplexP Numerator Denominator RealPart ImagPart Sin Cos Tan Asin Acos Atan Log Exp Sqrt NanP InfiniteP FiniteP SetCurrentInputPort SetCurrentOutputPort))
              (list tag (simplify-rec (cadr ast))))
             
             ;; Binary operations
             ((memq tag '(Plus Minus Times LessEqual GreaterEqual Equal Less Greater Cons SetCar SetCdr StringAppend Quotient Remainder Modulo FlPlus FlMinus FlTimes FlDiv FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual Eq Error StringRefInt WriteCharInt VectorRef MakeVector MakeBytevector WithExceptionHandler MakeRational MakeRectangular Atan2))
              (list tag (simplify-rec (cadr ast)) (simplify-rec (caddr ast))))
             
             ;; Ternary operations
             ((memq tag '(If))
              (list 'If (simplify-rec (cadr ast)) (simplify-rec (caddr ast)) (simplify-rec (cadddr ast))))
             
             ((memq tag '(VectorSet))
              (list 'VectorSet (simplify-rec (cadr ast)) (simplify-rec (caddr ast)) (simplify-rec (cadddr ast))))
             
             ;; Lambda expression
             ((eq? tag 'Lambda)
              (list 'Lambda (cadr ast) (simplify-rec (caddr ast))))
             
             ((eq? tag 'LambdaRest)
              (list 'LambdaRest (cadr ast) (caddr ast) (simplify-rec (cadddr ast))))
             
             ;; Let expression
             ((eq? tag 'Let)
              (let ((bindings (cadr ast))
                    (body (caddr ast)))
                (list 'Let
                      (map (lambda (b) (list (car b) (simplify-rec (cadr b)))) bindings)
                      (simplify-rec body))))
             
             ;; Letrec expression
             ((eq? tag 'Letrec)
              (let ((bindings (cadr ast))
                    (body (caddr ast)))
                (list 'Letrec
                      (map (lambda (b) (list (car b) (simplify-rec (cadr b)))) bindings)
                      (simplify-rec body))))
             
             ;; Procedure application (App)
             ((eq? tag 'App)
              (let ((op (simplify-rec (cadr ast)))
                    (operands (map simplify-rec (caddr ast))))
                (if (and (pair? op) (eq? (car op) 'Lambda))
                    (let ((vars (cadr op))
                          (body (caddr op)))
                      (if (= (length vars) (length operands))
                          ;; Convert immediate lambda to Let
                          (list 'Let
                                (zip-bindings vars operands)
                                body)
                          (list 'App op operands)))
                    (list 'App op operands))))
             
             (else ast))))))

    (define (simplify-ast ast)
      (simplify-rec (box-convert ast '())))
))

(define-library (simplify)
  (export simplify-ast)
  (import (scheme base) (scheme cxr))
  (begin
    (define (zip-bindings vars vals)
      (if (null? vars)
          '()
          (cons (list (car vars) (car vals))
                (zip-bindings (cdr vars) (cdr vals)))))

    (define (simplify-ast ast)
      (cond
        ((not (pair? ast)) ast)
        (else
         (let ((tag (car ast)))
           (cond
             ;; Immediate values (leaf nodes)
             ((memq tag '(Int Flonum Bool LitStr Var Null LitSym Void CommandLine CurrentOutputPort CurrentInputPort Gensym TriggerStackmapDump CollectGarbage ReadDatum))
              ast)
             
             ;; Unary operations
             ((memq tag '(Add1 Sub1 Car Cdr ReadFile CodeToString FlonumP IntegerToFlonum CallCC Raise IntegerP BooleanP SymbolP PairP StringP ProcedureP NullP Display SymbolToString StringToSymbol StringLength VectorP VectorLength BytevectorP CharToInteger OpenInputFile OpenOutputFile ClosePort ReadChar PortP EofObjectP))
              (list tag (simplify-ast (cadr ast))))
             
             ;; Binary operations
             ((memq tag '(Plus Minus Equal Less Greater Cons SetCar SetCdr StringAppend Quotient Remainder Modulo FlPlus FlMinus FlTimes FlDiv FlEqual FlLess FlGreater Eq Error StringRefInt WriteCharInt VectorRef MakeVector MakeBytevector WithExceptionHandler))
              (list tag (simplify-ast (cadr ast)) (simplify-ast (caddr ast))))
             
             ;; Ternary operations
             ((memq tag '(If))
              (list 'If (simplify-ast (cadr ast)) (simplify-ast (caddr ast)) (simplify-ast (cadddr ast))))
             
             ((memq tag '(VectorSet))
              (list 'VectorSet (simplify-ast (cadr ast)) (simplify-ast (caddr ast)) (simplify-ast (cadddr ast))))
             
             ;; Lambda expression
             ((eq? tag 'Lambda)
              (list 'Lambda (cadr ast) (simplify-ast (caddr ast))))
             
             ;; Let expression
             ((eq? tag 'Let)
              (let ((bindings (cadr ast))
                    (body (caddr ast)))
                (list 'Let
                      (map (lambda (b) (list (car b) (simplify-ast (cadr b)))) bindings)
                      (simplify-ast body))))
             
             ;; Letrec expression
             ((eq? tag 'Letrec)
              (let ((bindings (cadr ast))
                    (body (caddr ast)))
                (list 'Letrec
                      (map (lambda (b) (list (car b) (simplify-ast (cadr b)))) bindings)
                      (simplify-ast body))))
             
             ;; Procedure application (App)
             ((eq? tag 'App)
              (let ((op (simplify-ast (cadr ast)))
                    (operands (map simplify-ast (caddr ast))))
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
             
             (else ast))))))))

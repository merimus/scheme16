(define-library (type-inference)
  (export type-top type-bot
          type-fixnum type-flonum type-boolean type-char type-null
          type-pair type-vector type-bytevector type-symbol type-string
          type-procedure type-port type-eof
          type-union type-intersection type-difference
          type-subtype? type-equal? type-single? type-name
          type-of-literal
          extract-type-predicate
          infer-types-expr)
  (import (scheme base) (scheme cxr))
  (begin
    (define (env-set env var val)
      (cond
        ((null? env) (list (cons var val)))
        ((eq? (caar env) var) (cons (cons var val) (cdr env)))
        (else (cons (car env) (env-set (cdr env) var val)))))
    (define (fold proc init lst)
      (if (null? lst)
          init
          (fold proc (proc (car lst) init) (cdr lst))))

    ;; 1. Type Lattice Representation
    ;; We represent a type as a subset (list) of all possible primitive types.
    ;; This set-based representation trivially supports union, intersection, and subtraction.
    
    (define all-primitive-types
      '(fixnum flonum boolean char null pair vector bytevector symbol string procedure port eof))
    
    (define type-top all-primitive-types)
    (define type-bot '())
    
    (define type-fixnum '(fixnum))
    (define type-flonum '(flonum))
    (define type-boolean '(boolean))
    (define type-char '(char))
    (define type-null '(null))
    (define type-pair '(pair))
    (define type-vector '(vector))
    (define type-bytevector '(bytevector))
    (define type-symbol '(symbol))
    (define type-string '(string))
    (define type-procedure '(procedure))
    (define type-port '(port))
    (define type-eof '(eof))
    
    ;; 2. Lattice Operations
    
    (define (type-member x lst)
      (cond
        ((null? lst) #f)
        ((eq? x (car lst)) #t)
        (else (type-member x (cdr lst)))))

    (define (type-union t1 t2)
      (cond
        ((null? t1) t2)
        ((type-member (car t1) t2)
         (type-union (cdr t1) t2))
        (else
         (cons (car t1) (type-union (cdr t1) t2)))))
    
    (define (type-intersection t1 t2)
      (cond
        ((null? t1) '())
        ((type-member (car t1) t2)
         (cons (car t1) (type-intersection (cdr t1) t2)))
        (else
         (type-intersection (cdr t1) t2))))
    
    (define (type-difference t1 t2)
      (cond
        ((null? t1) '())
        ((type-member (car t1) t2)
         (type-difference (cdr t1) t2))
        (else
         (cons (car t1) (type-difference (cdr t1) t2)))))
    
    (define (type-subtype? t1 t2)
      (cond
        ((null? t1) #t)
        ((type-member (car t1) t2)
         (type-subtype? (cdr t1) t2))
        (else #f)))
    
    (define (type-equal? t1 t2)
      (and (type-subtype? t1 t2)
           (type-subtype? t2 t1)))
    
    (define (type-single? t)
      (= (length t) 1))
    
    (define (type-name t)
      (if (type-single? t)
          (car t)
          'unknown))
    
    ;; 3. Literal Type Matching
    (define (type-of-literal expr)
      (cond
        ((not (pair? expr)) type-top)
        (else
         (let ((tag (car expr)))
           (cond
             ((eq? tag 'Int) type-fixnum)
             ((eq? tag 'Flonum) type-flonum)
             ((eq? tag 'Bool) type-boolean)
             ((eq? tag 'Char) type-char)
             ((eq? tag 'LitStr) type-string)
             ((eq? tag 'Null) type-null)
             ((eq? tag 'LitSym) type-symbol)
             (else type-top))))))
    
    (define (extract-type-predicate expr)
      (if (and (pair? expr) (memq (car expr) '(IntegerP FlonumP BooleanP CharP NullP PairP SymbolP StringP VectorP BytevectorP ProcedureP PortP)))
          (let ((arg (cadr expr)))
            (if (and (pair? arg) (eq? (car arg) 'Var))
                (let ((var-name (cadr arg))
                      (pred-tag (car expr)))
                  (cons var-name
                        (cond
                          ((eq? pred-tag 'IntegerP) type-fixnum)
                          ((eq? pred-tag 'FlonumP) type-flonum)
                          ((eq? pred-tag 'BooleanP) type-boolean)
                          ((eq? pred-tag 'CharP) type-char)
                          ((eq? pred-tag 'NullP) type-null)
                          ((eq? pred-tag 'PairP) type-pair)
                          ((eq? pred-tag 'SymbolP) type-symbol)
                          ((eq? pred-tag 'StringP) type-string)
                          ((eq? pred-tag 'VectorP) type-vector)
                          ((eq? pred-tag 'BytevectorP) type-bytevector)
                          ((eq? pred-tag 'ProcedureP) type-procedure)
                          ((eq? pred-tag 'PortP) type-port)
                          (else type-top))))
                #f))
          #f))
    
    ;; 4. Local Type Inference Engine
    ;; Will map variables to their inferred types.
    ;; type-env is a list of (var-name . type) pairs.
    
    (define (infer-types-expr expr env)
      (cond
        ((not (pair? expr)) type-top)
        (else
         (let ((tag (car expr)))
           (cond
             ((memq tag '(Int Flonum Bool Char LitStr Null LitSym))
              (type-of-literal expr))
             
             ((eq? tag 'Var)
              (let ((name (cadr expr)))
                (let ((binding (assq name env)))
                  (if binding
                      (cdr binding)
                      type-top))))
             
             ((eq? tag 'Let)
              (let ((bindings (cadr expr))
                    (body (caddr expr)))
                ;; Compute the types of bound values first
                (let ((new-env (fold (lambda (b acc-env)
                                       (let ((name (car b))
                                             (val (cadr b)))
                                         (let ((val-type (infer-types-expr val acc-env)))
                                           (cons (cons name val-type) acc-env))))
                                     env
                                     bindings)))
                  (infer-types-expr body new-env))))
             
             ((eq? tag 'Letrec)
              (let ((bindings (cadr expr))
                    (body (caddr expr)))
                ;; For Letrec, values can be mutually recursive.
                ;; We initially bind all vars to type-top, then infer their values.
                (let* ((initial-env (fold (lambda (b acc-env)
                                            (cons (cons (car b) type-top) acc-env))
                                          env
                                          bindings))
                       (new-env (fold (lambda (b acc-env)
                                        (let ((name (car b))
                                              (val (cadr b)))
                                          (let ((val-type (infer-types-expr val acc-env)))
                                            (env-set acc-env name val-type))))
                                      initial-env
                                      bindings)))
                  (infer-types-expr body new-env))))
             
             ((eq? tag 'If)
              (let ((test (cadr expr))
                    (consequent (caddr expr))
                    (alternate (cadddr expr)))
                (let ((pred (extract-type-predicate test)))
                  (if pred
                      (let* ((var-name (car pred))
                             (target-type (cdr pred))
                             (old-type (cdr (or (assq var-name env) (cons var-name type-top))))
                             (consequent-env (env-set env var-name (type-intersection old-type target-type)))
                             (alternate-env (env-set env var-name (type-difference old-type target-type))))
                        (type-union (infer-types-expr consequent consequent-env)
                                    (infer-types-expr alternate alternate-env)))
                      (type-union (infer-types-expr consequent env)
                                  (infer-types-expr alternate env))))))
             
             ((eq? tag 'Lambda)
              type-procedure)
             
             ((eq? tag 'LambdaRest)
              type-procedure)
             
             ((memq tag '(Plus Minus Times Add1 Sub1 Quotient Remainder Modulo))
              type-fixnum)
             
             ((memq tag '(FlPlus FlMinus FlTimes FlDiv))
              type-flonum)
             
             ((memq tag '(Equal Less Greater LessEqual GreaterEqual FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual Eq NullP PairP IntegerP FlonumP BooleanP SymbolP CharP VectorP BytevectorP ProcedureP PortP))
              type-boolean)

             ((eq? tag 'App)
              ;; For Phase 1, we don't track procedure return types flow-sensitively.
              ;; Procedures are assumed to return type-top unless specialized later.
              type-top)
             
             (else type-top))))))
))

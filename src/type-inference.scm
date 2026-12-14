(define-library (type-inference)
  (export type-top type-bot
          type-fixnum type-flonum type-boolean type-char type-null
          type-pair type-vector type-bytevector type-symbol type-string
          type-procedure type-port type-eof type-bignum type-integer type-raw-ptr
          make-vector-type
          type-union type-intersection type-difference
          type-subtype? type-equal? type-single? type-name
          type-of-literal
          extract-type-predicate
          infer-types-expr
          collect-ast-metadata
          infer-letrec-parameter-types-worklist
          infer-and-collect-var-types
          set-global-inferred-types!
          get-global-inferred-types)
  (import (scheme base) (scheme cxr) (scheme write) (scheme16 compat) (scheme16 context) (srfi 8) (srfi 26) (srfi 69))
  (begin
    (define (env-set env var val)
      (cons (cons var val) env))
    (define (fold proc init lst)
      (if (null? lst)
          init
          (fold proc (proc (car lst) init) (cdr lst))))

    (define (set-global-inferred-types! types)
      (set-compiler-context-inferred-types! (current-compiler-context) types))
    (define (get-global-inferred-types)
      (compiler-context-inferred-types (current-compiler-context)))

    ;; 1. Type Lattice Representation (14-bit Canonical Fixnum Bitmask)
    ;; Primitive types are represented as exact fixnum bitmasks (0..16383).
    ;; When a vector carries a specialized element type other than type-top,
    ;; it is represented canonically as (cons mask elem-type).

    (define type-bot        0)
    (define type-fixnum     1)
    (define type-flonum     2)
    (define type-boolean    4)
    (define type-char       8)
    (define type-null       16)
    (define type-pair       32)
    (define type-vector     64)
    (define type-bytevector 128)
    (define type-symbol     256)
    (define type-string     512)
    (define type-procedure  1024)
    (define type-port       2048)
    (define type-eof        4096)
    (define type-bignum     8192)
    (define type-raw-ptr    16384)
    (define type-integer    8193)  ;; (%or type-fixnum type-bignum)
    (define type-top        16383) ;; all 14 bits set
    (define type-non-vector 16319) ;; (- type-top type-vector)

    (define (symbol->type-bit sym)
      (cond
        ((eq? sym 'fixnum)     type-fixnum)
        ((eq? sym 'flonum)     type-flonum)
        ((eq? sym 'boolean)    type-boolean)
        ((eq? sym 'char)       type-char)
        ((eq? sym 'null)       type-null)
        ((eq? sym 'pair)       type-pair)
        ((eq? sym 'vector)     type-vector)
        ((eq? sym 'bytevector) type-bytevector)
        ((eq? sym 'symbol)     type-symbol)
        ((eq? sym 'string)     type-string)
        ((eq? sym 'procedure)  type-procedure)
        ((eq? sym 'port)       type-port)
        ((eq? sym 'eof)        type-eof)
        ((eq? sym 'bignum)     type-bignum)
        ((memq sym '(raw-ptr u64 word uint64)) type-raw-ptr)
        (else 0)))

    ;; Normalize legacy S-expression type specs (e.g., '((vector . (flonum)))) in O(1) for canonical bitmasks
    (define (normalize-type t)
      (cond
        ((integer? t) t)
        ((null? t) type-bot)
        ((and (pair? t) (integer? (car t))) t)
        ((pair? t)
         (let loop ((lst t) (mask 0) (vec-elem #f))
           (if (null? lst)
               (with-vector-element-type mask vec-elem)
               (let ((item (car lst)))
                 (cond
                   ((eq? item 'vector)
                    (loop (cdr lst) (%or mask type-vector) type-top))
                   ((and (pair? item) (eq? (car item) 'vector))
                    (let ((ne (normalize-type (cdr item))))
                      (loop (cdr lst)
                            (%or mask type-vector)
                            (if vec-elem (type-union vec-elem ne) ne))))
                   ((symbol? item)
                    (loop (cdr lst) (%or mask (symbol->type-bit item)) vec-elem))
                   (else
                    (loop (cdr lst) mask vec-elem)))))))
        (else type-top)))

    (define (with-vector-element-type mask elem)
      (let ((non-vec (%and mask type-non-vector)))
        (cond
          ((or (not elem) (equal? elem type-bot)) non-vec)
          ((equal? elem type-top) (%or non-vec type-vector))
          (else (cons (%or non-vec type-vector) elem)))))

    (define (make-vector-type elem-type)
      (with-vector-element-type type-vector (normalize-type elem-type)))

    ;; 2. Lattice Operations

    (define (type-mask t)
      (let ((nt (normalize-type t)))
        (if (pair? nt) (car nt) nt)))

    (define (extract-vector-element-type t)
      (let ((nt (normalize-type t)))
        (cond
          ((pair? nt) (cdr nt))
          ((not (zero? (%and nt type-vector))) type-top)
          (else #f))))

    (define (type-union t1 t2)
      (if (and (integer? t1) (integer? t2))
          (%or t1 t2)
          (let* ((nt1 (normalize-type t1))
                 (nt2 (normalize-type t2))
                 (m1 (if (pair? nt1) (car nt1) nt1))
                 (m2 (if (pair? nt2) (car nt2) nt2))
                 (non-v-union (%or (%and m1 type-non-vector) (%and m2 type-non-vector)))
                 (e1 (extract-vector-element-type nt1))
                 (e2 (extract-vector-element-type nt2)))
            (cond
              ((and (not e1) (not e2)) non-v-union)
              ((not e1) (with-vector-element-type non-v-union e2))
              ((not e2) (with-vector-element-type non-v-union e1))
              (else (with-vector-element-type non-v-union (type-union e1 e2)))))))

    (define (type-intersection t1 t2)
      (if (and (integer? t1) (integer? t2))
          (%and t1 t2)
          (let* ((nt1 (normalize-type t1))
                 (nt2 (normalize-type t2))
                 (m1 (if (pair? nt1) (car nt1) nt1))
                 (m2 (if (pair? nt2) (car nt2) nt2))
                 (non-v-inter (%and (%and m1 type-non-vector) (%and m2 type-non-vector)))
                 (e1 (extract-vector-element-type nt1))
                 (e2 (extract-vector-element-type nt2)))
            (if (or (not e1) (not e2))
                non-v-inter
                (with-vector-element-type non-v-inter (type-intersection e1 e2))))))

    (define (type-difference t1 t2)
      (if (and (integer? t1) (integer? t2))
          (%and t1 (- type-top t2))
          (let* ((nt1 (normalize-type t1))
                 (nt2 (normalize-type t2))
                 (m1 (if (pair? nt1) (car nt1) nt1))
                 (m2 (if (pair? nt2) (car nt2) nt2))
                 (non-v-diff (%and (%and m1 type-non-vector) (- type-top (%and m2 type-non-vector))))
                 (e1 (extract-vector-element-type nt1))
                 (e2 (extract-vector-element-type nt2)))
            (cond
              ((not e1) non-v-diff)
              ((not e2) (with-vector-element-type non-v-diff e1))
              (else (with-vector-element-type non-v-diff (type-difference e1 e2)))))))

    (define (type-subtype? t1 t2)
      (if (and (integer? t1) (integer? t2))
          (= (%and t1 t2) t1)
          (equal? (type-difference t1 t2) type-bot)))

    (define (type-equal? t1 t2)
      (if (and (integer? t1) (integer? t2))
          (= t1 t2)
          (equal? (normalize-type t1) (normalize-type t2))))

    (define (type-single? t)
      (let ((m (type-mask t)))
        (and (> m 0) (= (%and m (- m 1)) 0))))

    (define (type-name t)
      (let ((m (type-mask t)))
        (cond
          ((= m type-fixnum)     'fixnum)
          ((= m type-flonum)     'flonum)
          ((= m type-boolean)    'boolean)
          ((= m type-char)       'char)
          ((= m type-null)       'null)
          ((= m type-pair)       'pair)
          ((= m type-vector)     'vector)
          ((= m type-bytevector) 'bytevector)
          ((= m type-symbol)     'symbol)
          ((= m type-string)     'string)
          ((= m type-procedure)  'procedure)
          ((= m type-port)       'port)
          ((= m type-eof)        'eof)
          ((= m type-bignum)     'bignum)
          ((= m type-raw-ptr)    'raw-ptr)
          (else 'unknown))))
    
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
                          ((eq? pred-tag 'IntegerP) type-integer)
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
    
    ;; 4. Global/Library Primitive Signatures (Phase 4)
    (define (symbol-suffix-eq? sym suffix)
      (let ((sym-str (symbol->string sym))
            (suf-str (symbol->string suffix)))
        (let ((sym-len (string-length sym-str))
              (suf-len (string-length suf-str)))
          (if (>= sym-len suf-len)
              (let ((part (substring sym-str (- sym-len suf-len) sym-len)))
                (and (string=? part suf-str)
                     (or (= sym-len suf-len)
                         (char=? (string-ref sym-str (- sym-len suf-len 1)) #\_))))
              #f))))

    (define primitive-signatures
      (list
        ;; 1. Fixnum
        (cons 'string-length type-fixnum)
        (cons 'vector-length type-fixnum)
        (cons 'bytevector-length type-fixnum)
        (cons 'char->integer type-fixnum)
        (cons 'flonum->integer type-fixnum)
        (cons 'string-ref-int type-fixnum)
        
        ;; 2. Flonum
        (cons 'integer->flonum type-flonum)
        (cons 'inexact type-flonum)
        (cons 'exact->inexact type-flonum)
        (cons 'fl+ type-flonum)
        (cons 'fl- type-flonum)
        (cons 'fl* type-flonum)
        (cons 'fl/ type-flonum)
        (cons 'flsqrt type-flonum)
        (cons 'sqrt type-flonum)
        (cons '%sqrt type-flonum)
        (cons 'flabs type-flonum)
        (cons 'flmin type-flonum)
        (cons 'flmax type-flonum)
        (cons 'sin type-flonum)
        (cons '%sin type-flonum)
        (cons 'cos type-flonum)
        (cons '%cos type-flonum)
        (cons 'tan type-flonum)
        (cons '%tan type-flonum)
        (cons 'asin type-flonum)
        (cons '%asin type-flonum)
        (cons 'acos type-flonum)
        (cons '%acos type-flonum)
        (cons 'atan type-flonum)
        (cons '%atan type-flonum)
        (cons '%atan2 type-flonum)
        (cons 'exp type-flonum)
        (cons '%exp type-flonum)
        (cons 'log type-flonum)
        (cons '%log type-flonum)
        
        ;; 3. Boolean
        (cons 'zero? type-boolean)
        (cons 'positive? type-boolean)
        (cons 'negative? type-boolean)
        (cons 'odd? type-boolean)
        (cons 'even? type-boolean)
        (cons 'number? type-boolean)
        (cons 'integer? type-boolean)
        (cons 'real? type-boolean)
        (cons 'rational? type-boolean)
        (cons 'complex? type-boolean)
        (cons 'exact? type-boolean)
        (cons 'inexact? type-boolean)
        (cons 'nan? type-boolean)
        (cons 'infinite? type-boolean)
        (cons 'finite? type-boolean)
        (cons 'char=? type-boolean)
        (cons 'char<? type-boolean)
        (cons 'char>? type-boolean)
        (cons 'char<=? type-boolean)
        (cons 'char>=? type-boolean)
        (cons 'string=? type-boolean)
        (cons 'vector? type-boolean)
        (cons 'bytevector? type-boolean)
        (cons 'string? type-boolean)
        (cons 'pair? type-boolean)
        (cons 'null? type-boolean)
        (cons 'boolean? type-boolean)
        (cons 'symbol? type-boolean)
        (cons 'procedure? type-boolean)
        (cons 'port? type-boolean)
        (cons 'eof-object? type-boolean)
        (cons 'eq? type-boolean)
        (cons 'eqv? type-boolean)
        (cons 'equal? type-boolean)
        
        ;; 4. Char
        (cons 'integer->char type-char)
        (cons 'char-upcase type-char)
        (cons 'char-downcase type-char)
        (cons 'string-ref type-char)
        
        ;; 5. String
        (cons 'make-string type-string)
        (cons 'string type-string)
        (cons 'list->string type-string)
        (cons 'string-append type-string)
        (cons 'substring type-string)
        (cons 'string-copy type-string)
        (cons 'number->string type-string)
        
        ;; 6. Vector
        (cons 'make-vector type-vector)
        (cons 'vector type-vector)
        (cons 'list->vector type-vector)
        (cons 'vector-copy type-vector)
        
        ;; 7. Bytevector
        (cons 'make-bytevector type-bytevector)
        (cons 'bytevector type-bytevector)
        (cons 'bytevector-copy type-bytevector)
        
        ;; 8. Pair
        (cons 'cons type-pair)
        
        ;; 9. Symbol
        (cons 'string->symbol type-symbol)
        
        ;; 10. Eof
        (cons 'eof-object type-eof)))

    (define primitive-lookup-cache (make-hash-table eq?))

    (define (lookup-primitive-signature sym)
      (hash-table-ref
        primitive-lookup-cache
        sym
        (lambda ()
          (let ((res (let loop ((lst primitive-signatures))
                       (cond
                         ((null? lst) #f)
                         ((symbol-suffix-eq? sym (caar lst))
                          (cdar lst))
                         (else (loop (cdr lst)))))))
            (hash-table-set! primitive-lookup-cache sym res)
            res))))

    ;; 5. Local Type Inference Engine
    ;; Will map variables to their inferred types.
    ;; type-env is a list of (var-name . type) pairs.
    
    (define (infer-types-expr expr env . opt-bindings)
      (let ((bindings (if (null? opt-bindings) '() (car opt-bindings))))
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
                        (let ((local-cell (assq name bindings)))
                          (if local-cell
                              (infer-types-expr (cdr local-cell) env bindings)
                              type-top))))))
               
               ((eq? tag 'Let)
                (let ((bindings-nodes (cadr expr))
                      (body (caddr expr)))
                  (let* ((new-bindings (fold (lambda (b acc-bindings)
                                               (cons (cons (car b) (cadr b)) acc-bindings))
                                             bindings
                                             bindings-nodes))
                         (new-env (fold (lambda (b acc-env)
                                          (let ((name (car b))
                                                (val (cadr b)))
                                            (let ((val-type (if (hash-table-ref/default global-mutated-vars-ht name #f)
                                                                type-top
                                                                (infer-types-expr val acc-env bindings))))
                                              (cons (cons name val-type) acc-env))))
                                        env
                                        bindings-nodes)))
                    (infer-types-expr body new-env new-bindings))))
               
               ((eq? tag 'Letrec)
                (let ((bindings-nodes (cadr expr))
                      (body (caddr expr)))
                  (let* ((new-bindings (fold (lambda (b acc-bindings)
                                               (cons (cons (car b) (cadr b)) acc-bindings))
                                             bindings
                                             bindings-nodes))
                         (initial-env (fold (lambda (b acc-env)
                                              (cons (cons (car b) type-top) acc-env))
                                            env
                                            bindings-nodes))
                         (new-env (fold (lambda (b acc-env)
                                          (let ((name (car b))
                                                (val (cadr b)))
                                            (let ((val-type (infer-types-expr val acc-env bindings)))
                                              (env-set acc-env name val-type))))
                                        initial-env
                                        bindings-nodes)))
                    (infer-types-expr body new-env new-bindings))))
               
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
                          (type-union (infer-types-expr consequent consequent-env bindings)
                                      (infer-types-expr alternate alternate-env bindings)))
                        (type-union (infer-types-expr consequent env bindings)
                                    (infer-types-expr alternate env bindings))))))
               
               ((eq? tag 'Lambda)
                type-procedure)
               
               ((eq? tag 'LambdaRest)
                type-procedure)
               
               ((memq tag '(FlonumToInteger CharToInteger StringLength VectorLength BytevectorLength StringRefInt BytevectorU8Ref PtrDiff PtrReadU8 PtrReadU16 PtrReadU32 PtrReadS8 PtrReadS16 PtrReadS32 RawPtrReadU8 RawPtrReadU16 RawPtrReadU32 RawPtrReadS8 RawPtrReadS16 RawPtrReadS32 AtomicRawLoadU32 AtomicRawLoadS32 AtomicRawFetchAddU32 AtomicRawFetchAddS32 AtomicRawCasU32 AtomicRawCasS32 GsXchgU32 AtomicRawXchgU32 PtrToFixnum Inb Inw Inl GsReadU32 Bswap16 Bswap32 Ctz64 Clz64 CpuCpuidReg))
                type-fixnum)

               ((memq tag '(PtrEqP PtrLtP PtrLeP PtrGtP PtrGeP PtrNullP CpuInterruptsEnabled))
                type-boolean)

               ((memq tag '(PtrAdd PtrSub PtrReadU64 RawPtrReadU64 AtomicRawLoadU64 AtomicRawFetchAddU64 AtomicRawCasU64 AtomicRawXchgU64 InlineAsmOut U64Add U64Sub U64Mul U64And U64Or U64Xor U64Not U64Shl U64Shr FixnumToPtr ObjectToRawPtr CPointerToRawPtr PtrNull StaticBufferAddr StaticIncbinAddr StaticAddr CpuReadCr2 CpuReadCr3 CpuRdmsr CpuRdtsc CpuXgetbv GsReadU64 Bswap64 PtrReadRbp))
                type-raw-ptr)

               ((memq tag '(Plus Minus Times Quotient Remainder Modulo))
                type-integer)
               
               ((memq tag '(FlPlus FlMinus FlTimes FlDiv IntegerToFlonum Sqrt Sin Cos Tan Asin Acos Atan Exp Log))
                type-flonum)
               
               ((memq tag '(IntegerToChar))
                type-char)

               ((memq tag '(StringToSymbol))
                type-symbol)

               ((memq tag '(SymbolToString))
                type-string)

               ((memq tag '(SymbolHash))
                type-fixnum)
               
               ((eq? tag 'VectorRef)
                (let ((vec (cadr expr)))
                  (let ((vec-type (infer-types-expr vec env bindings)))
                    (let ((elem (extract-vector-element-type vec-type)))
                      (or elem type-top)))))

               ((eq? tag 'VectorSet)
                type-top)

               ((eq? tag 'RawPtrToObject)
                type-top)

               ((eq? tag 'Begin)
                (let ((exprs (cdr expr)))
                  (if (null? exprs)
                      type-top
                      (let loop ((xs exprs))
                        (if (null? (cdr xs))
                            (infer-types-expr (car xs) env bindings)
                            (loop (cdr xs)))))))

               ((memq tag '(ForeignCall ForeignCallLeaf))
                (let ((sig-node (and (pair? (cdr expr))
                                     (pair? (cddr expr))
                                     (caddr expr))))
                  (if (and (pair? sig-node) (eq? (car sig-node) 'LitSym))
                      (let* ((str (symbol->string (cadr sig-node)))
                             (len (string-length str))
                             (arrow-idx
                               (let loop ((i 0))
                                 (cond
                                   ((>= (+ i 1) len) #f)
                                   ((and (char=? (string-ref str i) #\-)
                                         (char=? (string-ref str (+ i 1)) #\>))
                                    i)
                                   (else (loop (+ i 1)))))))
                        (if arrow-idx
                            (let ((ret-str (substring str (+ arrow-idx 2) len)))
                              (cond
                                ((member ret-str '("raw-ptr" "u64" "word" "uint64" "uintptr_t" "void*"))
                                 type-raw-ptr)
                                ((member ret-str '("int" "int32" "fixnum" "uint32" "int64" "size_t" "ssize_t"))
                                 type-fixnum)
                                ((string=? ret-str "bool")
                                 type-boolean)
                                ((member ret-str '("double" "float64" "flonum"))
                                 type-flonum)
                                (else type-top)))
                            type-top))
                      type-top)))

               ((memq tag '(Equal Less Greater LessEqual GreaterEqual FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual Eq NullP PairP IntegerP FlonumP BooleanP SymbolP CharP VectorP BytevectorP ProcedureP PortP))
                type-boolean)

               ((eq? tag 'App)
                (let ((op (cadr expr))
                      (operands (caddr expr)))
                  (if (and (pair? op) (eq? (car op) 'Var))
                      (let ((op-name (cadr op)))
                        (cond
                          ((symbol-suffix-eq? op-name 'make-vector)
                           (if (>= (length operands) 2)
                               (let ((fill-type (infer-types-expr (cadr operands) env bindings)))
                                 (make-vector-type fill-type))
                               (make-vector-type type-boolean)))
                          ((symbol-suffix-eq? op-name 'vector)
                           (let ((union-type (fold type-union type-bot (map (lambda (arg) (infer-types-expr arg env bindings)) operands))))
                             (make-vector-type union-type)))
                          ((symbol-suffix-eq? op-name 'hide)
                           (if (= (length operands) 2)
                               (infer-types-expr (cadr operands) env bindings)
                               type-top))
                          (else
                           (or (lookup-primitive-signature op-name)
                               (cond
                                  ((or (memq op-name '(+ - * / binary-+ binary-- binary-* binary-/))
                                       (symbol-suffix-eq? op-name '+)
                                       (symbol-suffix-eq? op-name '-)
                                       (symbol-suffix-eq? op-name '*)
                                       (symbol-suffix-eq? op-name '/)
                                       (symbol-suffix-eq? op-name 'binary-+)
                                       (symbol-suffix-eq? op-name 'binary--)
                                       (symbol-suffix-eq? op-name 'binary-*)
                                       (symbol-suffix-eq? op-name 'binary-/))
                                  (let ((types (map (lambda (arg) (infer-types-expr arg env bindings)) operands)))
                                    (let loop ((lst types) (any-flonum? #f) (all-integer? #t))
                                      (cond
                                        ((null? lst)
                                         (cond
                                           (any-flonum? type-flonum)
                                           (all-integer? type-integer)
                                           (else type-top)))
                                        (else
                                         (let ((t (car lst)))
                                           (loop (cdr lst)
                                                 (or any-flonum? (type-subtype? t type-flonum))
                                                 (and all-integer? (type-subtype? t type-integer)))))))))
                                 ((or (memq op-name '(quotient remainder modulo))
                                      (symbol-suffix-eq? op-name 'quotient)
                                      (symbol-suffix-eq? op-name 'remainder)
                                      (symbol-suffix-eq? op-name 'modulo))
                                  (let ((types (map (lambda (arg) (infer-types-expr arg env bindings)) operands)))
                                    (let loop ((lst types))
                                      (cond
                                        ((null? lst) type-integer)
                                        ((type-subtype? (car lst) type-integer)
                                         (loop (cdr lst)))
                                        (else type-top)))))
                                 ((or (memq op-name '(= < > <= >=))
                                      (symbol-suffix-eq? op-name '=)
                                      (symbol-suffix-eq? op-name '<)
                                      (symbol-suffix-eq? op-name '>)
                                      (symbol-suffix-eq? op-name '<=)
                                      (symbol-suffix-eq? op-name '>=))
                                  type-boolean)
                                 (else type-top))))))
                      type-top)))
               
               (else type-top)))))))

    ;; 5. Single-Pass Metadata Gathering & Local Worklist Solver (Phase 3)
    
    (define (append-map proc lst)
      (if (null? lst)
          '()
          (append (proc (car lst)) (append-map proc (cdr lst)))))

    (define (filter-map proc lst)
      (if (null? lst)
          '()
          (let ((res (proc (car lst))))
            (if res
                (cons res (filter-map proc (cdr lst)))
                (filter-map proc (cdr lst))))))

    (define (iota n)
      (let loop ((i 0) (acc '()))
        (if (= i n)
            (reverse acc)
            (loop (+ i 1) (cons i acc)))))

    (define (find pred lst)
      (cond
        ((null? lst) #f)
        ((pred (car lst)) (car lst))
        (else (find pred (cdr lst)))))

    (define (list-index pred lst)
      (let loop ((lst lst) (idx 0))
        (cond
          ((null? lst) #f)
          ((pred (car lst)) idx)
          (else (loop (cdr lst) (+ idx 1))))))

    (define (union-eq lst1 lst2)
      (cond
        ((null? lst1) lst2)
        ((memq (car lst1) lst2) (union-eq (cdr lst1) lst2))
        (else (cons (car lst1) (union-eq (cdr lst1) lst2)))))

    (define ast-metadata-cache (make-hash-table eq?))

    (define (clear-ast-metadata-cache!)
      (set! ast-metadata-cache (make-hash-table eq?)))

    (define (collect-ast-metadata ast)
      (cond
        ((hash-table-ref/default ast-metadata-cache ast #f) => (lambda (cached) cached))
        (else
         (let ((ref-counts (make-hash-table eq?))
               (call-sites (make-hash-table eq?)))
           (define (add-ref! var)
             (let ((cell (hash-table-ref/default ref-counts var #f)))
               (if cell
                   (set-cdr! cell (+ (cdr cell) 1))
                   (let ((new-cell (cons var 1)))
                     (hash-table-set! ref-counts var new-cell)))))
           (define (add-call-site! proc-name args local-bindings)
             (let ((cell (hash-table-ref/default call-sites proc-name #f)))
               (let ((entry (list args local-bindings)))
                 (if cell
                     (set-cdr! cell (cons entry (cdr cell)))
                     (let ((new-cell (cons proc-name (list entry))))
                       (hash-table-set! call-sites proc-name new-cell))))))
           (define (rec node local-bindings)
             (cond
               ((not (pair? node)) #f)
               (else
                (let ((tag (car node)))
                  (cond
                    ((eq? tag 'Var)
                     (add-ref! (cadr node)))
                    ((eq? tag 'SetVar)
                     (rec (caddr node) local-bindings))
                    ((eq? tag 'App)
                     (let ((op (cadr node))
                           (operands (caddr node)))
                       (if (and (pair? op) (eq? (car op) 'Var))
                           (add-call-site! (cadr op) operands local-bindings)
                           (rec op local-bindings))
                       (for-each (lambda (o) (rec o local-bindings)) operands)))
                    ((eq? tag 'Program)
                     (for-each (lambda (b) (rec (cadr b) local-bindings)) (cadr node))
                     (rec (caddr node) local-bindings))
                    ((eq? tag 'Let)
                     (for-each (lambda (b) (rec (cadr b) local-bindings)) (cadr node))
                     (let ((new-bindings (append (map (lambda (b) (cons (car b) (cadr b))) (cadr node))
                                                 local-bindings)))
                       (rec (caddr node) new-bindings)))
                    ((eq? tag 'Letrec)
                     (for-each (lambda (b) (rec (cadr b) local-bindings)) (cadr node))
                     (let ((new-bindings (append (map (lambda (b) (cons (car b) (cadr b))) (cadr node))
                                                 local-bindings)))
                       (rec (caddr node) new-bindings)))
                    ((eq? tag 'Lambda)
                     (rec (caddr node) local-bindings))
                    ((eq? tag 'LambdaRest)
                     (rec (cadddr node) local-bindings))
                    ((eq? tag 'If)
                     (rec (cadr node) local-bindings)
                     (rec (caddr node) local-bindings)
                     (rec (cadddr node) local-bindings))
                    ((eq? tag 'Begin)
                     (for-each (lambda (o) (rec o local-bindings)) (cdr node)))
                    (else
                     (for-each (lambda (o) (rec o local-bindings)) (cdr node))))))))
           (rec ast '())
           (let ((res (cons ref-counts call-sites)))
             (hash-table-set! ast-metadata-cache ast res)
             res)))))

    (define global-lifted-procedures '())

    (define (infer-letrec-parameter-types-worklist bindings outer-env ref-counts call-sites)
      (let* ((procs (filter-map (lambda (b)
                                  (let ((name (car b))
                                        (val (cadr b)))
                                    (let ((refs (hash-table-ref/default ref-counts name #f))
                                          (lam (cond
                                                 ((and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                                                  val)
                                                 ((and (pair? val) (eq? (car val) 'MakeClosure))
                                                  (let ((lifted (find (lambda (p) (eq? (cadr p) (cadr val))) global-lifted-procedures)))
                                                    (and lifted
                                                         (if (eq? (car lifted) 'LambdaLabel)
                                                             (list 'Lambda (cadddr lifted) (list-ref lifted 4))
                                                             (list 'LambdaRest (cadddr lifted) (list-ref lifted 4) (list-ref lifted 5))))))
                                                 (else #f))))
                                      (if lam
                                          (list name
                                                (cadr lam)
                                                (cdr (or (hash-table-ref/default call-sites name #f) '(Void)))
                                                lam)
                                          #f))))
                                bindings)))
        (if (null? procs)
            '()
            (let* ((all-params (append-map (lambda (p-info)
                                             (map (lambda (p) (cons p type-bot)) (cadr p-info)))
                                           procs))
                    (worklist (map car all-params))
                    (param-env all-params)
                    (dependents-ht (make-hash-table eq?)))
               (define (add-dep! src-param target-param)
                 (let ((curr (hash-table-ref/default dependents-ht src-param '())))
                   (if (not (memq target-param curr))
                       (hash-table-set! dependents-ht src-param (cons target-param curr)))))
               (define (collect-vars e)
                 (cond
                   ((not (pair? e)) (if (symbol? e) (list e) '()))
                   ((eq? (car e) 'Var) (list (cadr e)))
                   (else (append-map collect-vars (cdr e)))))
               (for-each
                (lambda (p-info)
                  (let ((target-params (cadr p-info))
                        (call-sites-list (caddr p-info)))
                    (for-each
                     (lambda (entry)
                       (let ((args (car entry)))
                         (let loop-idx ((as args) (idx 0))
                           (if (not (null? as))
                               (begin
                                 (if (< idx (length target-params))
                                     (let ((target-p (list-ref target-params idx))
                                           (arg-vars (collect-vars (car as))))
                                       (for-each
                                        (lambda (v)
                                          (if (assq v param-env)
                                              (add-dep! v target-p)))
                                        arg-vars)))
                                 (loop-idx (cdr as) (+ idx 1)))))))
                     call-sites-list)))
                procs)
               (letrec ((solve (lambda (wl)
                                 (if (null? wl)
                                     param-env
                                     (let* ((p (car wl))
                                            (p-info (find (lambda (pi) (memq p (cadr pi))) procs))
                                            (proc-name (car p-info))
                                            (params (cadr p-info))
                                            (call-sites-list (caddr p-info))
                                            (idx (list-index (lambda (x) (eq? x p)) params))
                                            (eval-env (append param-env outer-env))
                                            (old-type (cdr (assq p param-env)))
                                            (new-type (if (null? call-sites-list)
                                                          type-top
                                                          (fold (lambda (entry acc-type)
                                                                  (let ((args (car entry))
                                                                        (bindings (cadr entry)))
                                                                    (if (< idx (length args))
                                                                        (type-union acc-type (infer-types-expr (list-ref args idx) eval-env bindings))
                                                                        acc-type)))
                                                                type-bot
                                                                call-sites-list))))
                                       (if (not (type-equal? old-type new-type))
                                           (begin
                                             (let ((cell (assq p param-env)))
                                               (set-cdr! cell new-type))
                                             (solve (union-eq (cdr wl) (hash-table-ref/default dependents-ht p '()))))
                                           (solve (cdr wl))))))))
                 (solve worklist))))))

    (define global-mutated-vars-ht (make-hash-table eq?))
    (define (mark-mutated-vars! node)
      (cond
        ((not (pair? node)) #f)
        ((memq (car node) '(Quote Lit LitSym LitStr Int Flonum Bool Char Null Void)) #f)
        ((and (eq? (car node) 'SetVar)
              (pair? (cdr node))
              (symbol? (cadr node))
              (pair? (cddr node)))
         (hash-table-set! global-mutated-vars-ht (cadr node) #t)
         (mark-mutated-vars! (caddr node)))
        (else
         (mark-mutated-vars! (car node))
         (mark-mutated-vars! (cdr node)))))

    (define (infer-and-collect-var-types ast)
      (clear-ast-metadata-cache!)
      (set! global-mutated-vars-ht (make-hash-table eq?))
      (mark-mutated-vars! ast)
      (if (and (pair? ast) (eq? (car ast) 'Program) (> (length ast) 3))
          (set! global-lifted-procedures (list-ref ast 3))
          (set! global-lifted-procedures '()))
      (let* ((pass1-ht (make-hash-table eq?))
             (pass1-types (letrec ((add-type! (lambda (var t)
                                                (let ((existing (hash-table-ref/default pass1-ht var #f)))
                                                  (hash-table-set! pass1-ht var
                                                                   (if existing (type-union existing t) t)))))
                                   (rec (lambda (node type-env)
                                          (cond
                                            ((not (pair? node)) #f)
                                            (else
                                             (let ((tag (car node)))
                                               (cond
                                                 ((eq? tag 'Var)
                                                  (let ((var (cadr node)))
                                                    (let ((t (cdr (or (assq var type-env) (cons var type-top)))))
                                                      (add-type! var t))))
                                                 ((eq? tag 'Let)
                                                  (let ((bindings (cadr node))
                                                        (body (caddr node)))
                                                    (for-each (lambda (b) (rec (cadr b) type-env)) bindings)
                                                    (let* ((new-env (fold (lambda (b acc-env)
                                                                            (let* ((var (car b))
                                                                                   (val (cadr b))
                                                                                   (t (if (hash-table-ref/default global-mutated-vars-ht var #f)
                                                            type-top
                                                            (infer-types-expr val acc-env))))
                                                                              (add-type! var t)
                                                                              (env-set acc-env var t)))
                                                                          type-env
                                                                          bindings)))
                                                      (rec body new-env))))
                                                 ((eq? tag 'Letrec)
                                                  (let ((bindings (cadr node))
                                                        (body (caddr node)))
                                                    (let* ((initial-env (fold (lambda (b acc-env)
                                                                                (cons (cons (car b) type-top) acc-env))
                                                                              type-env
                                                                              bindings))
                                                           (new-env (fold (lambda (b acc-env)
                                                                            (let* ((var (car b))
                                                                                   (val (cadr b))
                                                                                   (t (if (hash-table-ref/default global-mutated-vars-ht var #f)
                                                            type-top
                                                            (infer-types-expr val acc-env))))
                                                                              (add-type! var t)
                                                                              (env-set acc-env var t)))
                                                                          initial-env
                                                                          bindings)))
                                                      (for-each (lambda (b) (rec (cadr b) new-env)) bindings)
                                                      (rec body new-env))))
                                                 ((eq? tag 'Lambda)
                                                  (let ((params (cadr node))
                                                        (body (caddr node)))
                                                    (let ((new-env (fold (lambda (p acc-env)
                                                                           (let ((existing (assq p acc-env)))
                                                                             (if existing
                                                                                 acc-env
                                                                                 (begin
                                                                                   (add-type! p type-top)
                                                                                   (cons (cons p type-top) acc-env)))))
                                                                         type-env
                                                                         params)))
                                                      (rec body new-env))))
                                                 ((eq? tag 'LambdaRest)
                                                  (let ((params (cadr node))
                                                        (rest-param (caddr node))
                                                        (body (cadddr node)))
                                                    (let* ((new-env1 (fold (lambda (p acc-env)
                                                                             (let ((existing (assq p acc-env)))
                                                                               (if existing
                                                                                   acc-env
                                                                                   (begin
                                                                                     (add-type! p type-top)
                                                                                     (cons (cons p type-top) acc-env)))))
                                                                           type-env
                                                                           params))
                                                           (new-env (let ((existing (assq rest-param new-env1)))
                                                                      (if existing
                                                                          new-env1
                                                                          (begin
                                                                            (add-type! rest-param type-top)
                                                                            (cons (cons rest-param type-top) new-env1))))))
                                                      (rec body new-env))))
                                                 ((eq? tag 'If)
                                                  (let ((test (cadr node))
                                                        (consequent (caddr node))
                                                        (alternate (cadddr node)))
                                                    (rec test type-env)
                                                    (let ((pred (extract-type-predicate test)))
                                                      (if pred
                                                          (let* ((var-name (car pred))
                                                                 (target-type (cdr pred))
                                                                 (old-type (cdr (or (assq var-name type-env) (cons var-name type-top))))
                                                                 (consequent-type (type-intersection old-type target-type))
                                                                 (alternate-type (type-difference old-type target-type)))
                                                            (rec consequent (env-set type-env var-name consequent-type))
                                                            (rec alternate (env-set type-env var-name alternate-type)))
                                                          (begin
                                                            (rec consequent type-env)
                                                            (rec alternate type-env))))))
                                                 ((eq? tag 'Program)
                                                  (let ((bindings (cadr node))
                                                        (body (caddr node)))
                                                    (let* ((meta (collect-ast-metadata node))
                                                           (ref-counts (car meta))
                                                           (call-sites (cdr meta))
                                                           (param-env (infer-letrec-parameter-types-worklist bindings type-env ref-counts call-sites))
                                                           (dummy (for-each (lambda (cell) (add-type! (car cell) (cdr cell))) param-env))
                                                           (initial-env (append param-env type-env))
                                                           (new-env (fold (lambda (b acc-env)
                                                                            (let* ((var (car b))
                                                                                   (val (cadr b))
                                                                                   (t (if (hash-table-ref/default global-mutated-vars-ht var #f)
                                                            type-top
                                                            (infer-types-expr val acc-env))))
                                                                              (add-type! var t)
                                                                              (env-set acc-env var t)))
                                                                          initial-env
                                                                          bindings)))
                                                      (for-each (lambda (b) (rec (cadr b) new-env)) bindings)
                                                      (rec body new-env)
                                                      (when (> (length node) 3)
                                                        (for-each (lambda (p) (rec p new-env)) (list-ref node 3))))))
                                                 ((eq? tag 'LambdaLabel)
                                                  (let ((params (cadddr node))
                                                        (body (list-ref node 4)))
                                                    (let ((new-env (fold (lambda (p acc-env)
                                                                           (let ((existing (assq p acc-env)))
                                                                             (if existing
                                                                                 acc-env
                                                                                 (begin
                                                                                   (add-type! p type-top)
                                                                                   (cons (cons p type-top) acc-env)))))
                                                                         type-env
                                                                         params)))
                                                      (rec body new-env))))
                                                 ((eq? tag 'LambdaRestLabel)
                                                  (let ((params (cadddr node))
                                                        (rest-param (list-ref node 4))
                                                        (body (list-ref node 5)))
                                                    (let* ((new-env1 (fold (lambda (p acc-env)
                                                                             (let ((existing (assq p acc-env)))
                                                                               (if existing
                                                                                   acc-env
                                                                                   (begin
                                                                                     (add-type! p type-top)
                                                                                     (cons (cons p type-top) acc-env)))))
                                                                           type-env
                                                                           params))
                                                           (new-env (if (assq rest-param new-env1)
                                                                        new-env1
                                                                        (begin
                                                                          (add-type! rest-param type-top)
                                                                          (cons (cons rest-param type-top) new-env1)))))
                                                      (rec body new-env))))
                                                 ((eq? tag 'JoinLabel)
                                                  (let ((params (caddr node))
                                                        (body (cadddr node)))
                                                    (let ((new-env (fold (lambda (p acc-env)
                                                                           (let ((existing (assq p acc-env)))
                                                                             (if existing
                                                                                 acc-env
                                                                                 (begin
                                                                                   (add-type! p type-top)
                                                                                   (cons (cons p type-top) acc-env)))))
                                                                         type-env
                                                                         params)))
                                                      (rec body new-env))))
                                                 ((eq? tag 'VectorSet)
                                                  (let ((vec-node (cadr node))
                                                        (idx-node (caddr node))
                                                        (val-node (cadddr node)))
                                                    (when (and (pair? vec-node) (eq? (car vec-node) 'Var))
                                                      (add-type! (cadr vec-node)
                                                                 (make-vector-type (infer-types-expr val-node type-env))))
                                                    (rec vec-node type-env)
                                                    (rec idx-node type-env)
                                                    (rec val-node type-env)))
                                                 ((and (eq? tag 'App)
                                                       (pair? (cadr node))
                                                       (eq? (caadr node) 'Var)
                                                       (symbol-suffix-eq? (cadadr node) 'vector-set!)
                                                       (= (length (caddr node)) 3))
                                                  (let* ((args (caddr node))
                                                         (vec-node (car args))
                                                         (val-node (caddr args)))
                                                    (when (and (pair? vec-node) (eq? (car vec-node) 'Var))
                                                      (add-type! (cadr vec-node)
                                                                 (make-vector-type (infer-types-expr val-node type-env))))
                                                    (rec (cadr node) type-env)
                                                    (for-each (lambda (child) (rec child type-env)) args)))
                                                 (else
                                                  (for-each (lambda (child) (rec child type-env)) (cdr node))))))))))
                            (rec ast '())
                            (hash-table->alist pass1-ht)))
             (var-types-ht (make-hash-table eq?)))
        (letrec ((add-type! (lambda (var t)
                              (let ((existing (hash-table-ref/default var-types-ht var #f)))
                                (hash-table-set! var-types-ht var
                                                 (if existing (type-union existing t) t)))))
                 (rec (lambda (node type-env)
                        (cond
                          ((not (pair? node)) #f)
                          (else
                           (let ((tag (car node)))
                             (cond
                               ((eq? tag 'Var)
                                (let ((var (cadr node)))
                                  (let ((t (cdr (or (assq var type-env) (cons var type-top)))))
                                    (add-type! var t))))
                               ((eq? tag 'Let)
                                (let ((bindings (cadr node))
                                      (body (caddr node)))
                                  (for-each (lambda (b) (rec (cadr b) type-env)) bindings)
                                  (let* ((new-env (fold (lambda (b acc-env)
                                                          (let* ((var (car b))
                                                                 (val (cadr b))
                                                                 (inferred (infer-types-expr val acc-env))
                                                                 (p1 (hash-table-ref/default pass1-ht var #f))
                                                                 (t (if p1 (type-union inferred p1) inferred)))
                                                            (add-type! var t)
                                                            (env-set acc-env var t)))
                                                        type-env
                                                        bindings)))
                                    (rec body new-env))))
                               ((eq? tag 'Letrec)
                                (let ((bindings (cadr node))
                                      (body (caddr node)))
                                  (let* ((meta (collect-ast-metadata node))
                                         (ref-counts (car meta))
                                         (call-sites (cdr meta))
                                         (param-env (infer-letrec-parameter-types-worklist bindings (append pass1-types type-env) ref-counts call-sites))
                                         (dummy (for-each (lambda (cell) (add-type! (car cell) (cdr cell))) param-env))
                                         (initial-env (append param-env type-env))
                                         (new-env (fold (lambda (b acc-env)
                                                          (let* ((var (car b))
                                                                 (val (cadr b))
                                                                 (inferred (infer-types-expr val acc-env))
                                                                 (p1 (hash-table-ref/default pass1-ht var #f))
                                                                 (t (if p1 (type-union inferred p1) inferred)))
                                                            (add-type! var t)
                                                            (env-set acc-env var t)))
                                                        initial-env
                                                        bindings)))
                                    (for-each (lambda (b) (rec (cadr b) new-env)) bindings)
                                    (rec body new-env))))
                               ((eq? tag 'Lambda)
                                (let ((params (cadr node))
                                      (body (caddr node)))
                                  (let ((new-env (fold (lambda (p acc-env)
                                                         (let ((t (cdr (or (assq p type-env) (cons p type-top)))))
                                                           (add-type! p t)
                                                           (cons (cons p t) acc-env)))
                                                       type-env
                                                       params)))
                                    (rec body new-env))))
                               ((eq? tag 'LambdaRest)
                                (let ((params (cadr node))
                                      (rest-param (caddr node))
                                      (body (cadddr node)))
                                  (let* ((new-env1 (fold (lambda (p acc-env)
                                                           (let ((t (cdr (or (assq p type-env) (cons p type-top)))))
                                                             (add-type! p t)
                                                             (cons (cons p t) acc-env)))
                                                         type-env
                                                         params))
                                         (new-env (begin
                                                    (add-type! rest-param type-top)
                                                    (cons (cons rest-param type-top) new-env1))))
                                    (rec body new-env))))
                               ((eq? tag 'If)
                                (let ((test (cadr node))
                                      (consequent (caddr node))
                                      (alternate (cadddr node)))
                                  (rec test type-env)
                                  (let ((pred (extract-type-predicate test)))
                                    (if pred
                                        (let* ((var-name (car pred))
                                               (target-type (cdr pred))
                                               (old-type (cdr (or (assq var-name type-env) (cons var-name type-top))))
                                               (consequent-type (type-intersection old-type target-type))
                                               (alternate-type (type-difference old-type target-type)))
                                          (rec consequent (env-set type-env var-name consequent-type))
                                          (rec alternate (env-set type-env var-name alternate-type)))
                                        (begin
                                          (rec consequent type-env)
                                          (rec alternate type-env))))))
                               ((eq? tag 'Program)
                                (let ((bindings (cadr node))
                                      (body (caddr node)))
                                  (let* ((new-env (fold (lambda (b acc-env)
                                                          (let* ((var (car b))
                                                                 (val (cadr b))
                                                                 (t (if (hash-table-ref/default global-mutated-vars-ht var #f)
                                                            type-top
                                                            (infer-types-expr val acc-env))))
                                                            (add-type! var t)
                                                            (env-set acc-env var t)))
                                                        type-env
                                                        bindings)))
                                    (for-each (lambda (b) (rec (cadr b) new-env)) bindings)
                                    (rec body new-env)
                                    (when (> (length node) 3)
                                      (for-each (lambda (p) (rec p new-env)) (list-ref node 3))))))
                               ((eq? tag 'LambdaLabel)
                                (let ((params (cadddr node))
                                      (body (list-ref node 4)))
                                  (let ((new-env (fold (lambda (p acc-env)
                                                         (let ((t (cdr (or (assq p type-env) (cons p type-top)))))
                                                           (add-type! p t)
                                                           (cons (cons p t) acc-env)))
                                                       type-env
                                                       params)))
                                    (rec body new-env))))
                               ((eq? tag 'LambdaRestLabel)
                                (let ((params (cadddr node))
                                      (rest-param (list-ref node 4))
                                      (body (list-ref node 5)))
                                  (let* ((new-env1 (fold (lambda (p acc-env)
                                                           (let ((t (cdr (or (assq p type-env) (cons p type-top)))))
                                                             (add-type! p t)
                                                             (cons (cons p t) acc-env)))
                                                         type-env
                                                         params))
                                         (new-env (let ((t (cdr (or (assq rest-param new-env1) (cons rest-param type-top)))))
                                                    (add-type! rest-param t)
                                                    (cons (cons rest-param t) new-env1))))
                                    (rec body new-env))))
                               ((eq? tag 'JoinLabel)
                                (let ((params (caddr node))
                                      (body (cadddr node)))
                                  (let ((new-env (fold (lambda (p acc-env)
                                                         (let ((t (cdr (or (assq p type-env) (cons p type-top)))))
                                                           (add-type! p t)
                                                           (cons (cons p t) acc-env)))
                                                       type-env
                                                       params)))
                                    (rec body new-env))))
                               (else
                                (for-each (lambda (child) (rec child type-env)) (cdr node))))))))))
          (rec ast '())
          (hash-table->alist var-types-ht))))))

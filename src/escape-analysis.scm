;;; Scheme16 Interprocedural Escape Analysis & Object Origin Classification
(define-library (escape-analysis)
  (export analyze-escapes
          lookup-var-escape
          var-escapes?
          var-no-escape?
          var-arg-escape?)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (srfi 1)
          (srfi 69)
          (scheme16 ast-utils)
          (scheme16 compat))
  (begin

    (define (make-escape-info)
      (list (make-hash-table eq?)  ; 0: var -> escape-status ('no-escape, 'arg-escape, 'global-escape)
            (make-hash-table eq?)  ; 1: var -> list of contained vars (parent -> children)
            (make-hash-table eq?)  ; 2: var -> list of containing vars (child -> parents)
            (make-hash-table eq?)  ; 3: var -> allocation-kind ('cons, 'vector, 'bytevector, 'lambda, 'other)
            (make-hash-table eq?)  ; 4: global vars set
            (make-hash-table eq?)  ; 5: proc-name -> list of param symbols
            (make-hash-table eq?)  ; 6: param symbol -> list of passed arg vars
            ))

    (define (escape-info-status-ht info) (list-ref info 0))
    (define (escape-info-contains-ht info) (list-ref info 1))
    (define (escape-info-parents-ht info) (list-ref info 2))
    (define (escape-info-kind-ht info) (list-ref info 3))
    (define (escape-info-globals-ht info) (list-ref info 4))
    (define (escape-info-proc-params info) (list-ref info 5))
    (define (escape-info-param-args info) (list-ref info 6))

    (define (lookup-var-escape info sym)
      (hash-table-ref/default (escape-info-status-ht info) sym 'global-escape))

    (define (var-escapes? info sym)
      (eq? (lookup-var-escape info sym) 'global-escape))

    (define (var-no-escape? info sym)
      (eq? (lookup-var-escape info sym) 'no-escape))

    (define (var-arg-escape? info sym)
      (eq? (lookup-var-escape info sym) 'arg-escape))

    (define (mark-escape! info sym status worklist-box)
      (let* ((ht (escape-info-status-ht info))
             (curr (hash-table-ref/default ht sym 'no-escape)))
        (cond
          ((eq? curr 'global-escape) #f)
          ((and (eq? curr 'arg-escape) (eq? status 'arg-escape)) #f)
          (else
           (hash-table-set! ht sym status)
           (set-car! worklist-box (cons sym (car worklist-box)))))))

    (define (add-contains-edge! info parent child)
      (when (and (symbol? parent) (symbol? child))
        (let ((contains (escape-info-contains-ht info))
              (parents (escape-info-parents-ht info)))
          (let ((curr-children (hash-table-ref/default contains parent '())))
            (unless (memq child curr-children)
              (hash-table-set! contains parent (cons child curr-children))))
          (let ((curr-parents (hash-table-ref/default parents child '())))
            (unless (memq parent curr-parents)
              (hash-table-set! parents child (cons parent curr-parents)))))))

    (define (add-param-arg-edge! info param arg-var)
      (when (and (symbol? param) (symbol? arg-var))
        (let ((param-args (escape-info-param-args info)))
          (let ((curr-args (hash-table-ref/default param-args param '())))
            (unless (memq arg-var curr-args)
              (hash-table-set! param-args param (cons arg-var curr-args)))))))

    (define (raw-vector-alloc-node? node)
      (and (pair? node)
           (eq? (car node) 'AllocateRawNurseryObject)
           (pair? (cdr node))
           (equal? (cadr node) '(Int 4))
           (pair? (cddr node))))

    (define (raw-bytevector-alloc-node? node)
      (and (pair? node)
           (eq? (car node) 'AllocateRawNurseryObject)
           (pair? (cdr node))
           (equal? (cadr node) '(Int 5))
           (pair? (cddr node))))

    (define (allocation-node? node)
      (and (pair? node)
           (or (memq (car node) '(Cons MakeVector MakeBytevector Lambda LambdaRest))
               (raw-vector-alloc-node? node)
               (raw-bytevector-alloc-node? node))))

    (define (allocation-kind node)
      (if (pair? node)
          (cond
            ((raw-vector-alloc-node? node) 'vector)
            ((raw-bytevector-alloc-node? node) 'bytevector)
            (else
             (case (car node)
               ((Cons) 'cons)
               ((MakeVector) 'vector)
               ((MakeBytevector) 'bytevector)
               ((Lambda LambdaRest) 'lambda)
               (else 'other))))
          'other))

    (define (extract-contained-vars val-node)
      (let ((vars '()))
        (letrec ((walk (lambda (n)
                         (when (pair? n)
                           (if (eq? (car n) 'Var)
                               (set! vars (cons (cadr n) vars))
                               (for-each walk (cdr n)))))))
          (walk val-node)
          (reverse vars))))

    ;; Analyze AST to classify escapes
    (define (analyze-escapes ast)
      (let* ((info (make-escape-info))
             (worklist-box (list '()))
             (status-ht (escape-info-status-ht info))
             (kind-ht (escape-info-kind-ht info))
             (globals-ht (escape-info-globals-ht info))
             (proc-params (escape-info-proc-params info)))

        ;; Pass 1: Collect bindings and initialize escape lattice
        (define (collect-bindings! node)
          (when (pair? node)
            (let ((tag (car node)))
              (case tag
                ((Program)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (for-each
                    (lambda (b)
                      (let ((var (car b))
                            (val (cadr b)))
                        (hash-table-set! globals-ht var #t)
                        (when (and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                          (let ((params (if (eq? (car val) 'Lambda)
                                            (cadr val)
                                            (append (cadr val) (list (caddr val))))))
                            (hash-table-set! proc-params var params)))
                        (when (allocation-node? val)
                          (hash-table-set! kind-ht var (allocation-kind val)))
                        (for-each
                         (lambda (cvar)
                           (add-contains-edge! info var cvar))
                         (extract-contained-vars val))
                        (collect-bindings! val)))
                    bindings)
                   (collect-bindings! body)))

                ((Let Letrec)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (for-each
                    (lambda (b)
                      (let ((var (car b))
                            (val (cadr b)))
                        (hash-table-set! status-ht var 'no-escape)
                        (when (and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                          (let ((params (if (eq? (car val) 'Lambda)
                                            (cadr val)
                                            (append (cadr val) (list (caddr val))))))
                            (hash-table-set! proc-params var params)))
                        (when (and (pair? val) (eq? (car val) 'JoinLabel))
                          (hash-table-set! proc-params var (caddr val)))
                        (when (allocation-node? val)
                          (hash-table-set! kind-ht var (allocation-kind val)))
                        (for-each
                         (lambda (cvar)
                           (add-contains-edge! info var cvar))
                         (extract-contained-vars val))
                        (collect-bindings! val)))
                    bindings)
                   (collect-bindings! body)))

                ((Lambda)
                 (let ((params (cadr node))
                       (body (caddr node)))
                   (for-each (lambda (p) (hash-table-set! status-ht p 'no-escape)) params)
                   (collect-bindings! body)))

                ((LambdaRest)
                 (let ((params (cadr node))
                       (rest (caddr node))
                       (body (cadddr node)))
                   (for-each (lambda (p) (hash-table-set! status-ht p 'no-escape)) params)
                   (hash-table-set! status-ht rest 'no-escape)
                   (collect-bindings! body)))

                ((JoinLabel)
                 (let ((lbl (cadr node))
                       (params (caddr node))
                       (body (cadddr node)))
                   (hash-table-set! proc-params lbl params)
                   (for-each (lambda (p) (hash-table-set! status-ht p 'no-escape)) params)
                   (collect-bindings! body)))

                (else
                 (for-each collect-bindings! (cdr node)))))))

        ;; Pass 2: Traverse AST and identify escape sites
        ;; tail?: Is this node in return/escape position?
        ;; active-scope: list of local variables currently bound in scope
        (define (scan-escapes! node tail? active-scope)
          (when (pair? node)
            (let ((tag (car node)))
              (case tag
                ((Var)
                 (let ((sym (cadr node)))
                   (mark-escape! info sym 'global-escape worklist-box)))

                ((Let Letrec)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (let ((new-scope (append (map car bindings) active-scope)))
                     (for-each
                      (lambda (b)
                        (let ((b-var (car b))
                              (b-val (cadr b)))
                          (cond
                            ((and (pair? b-val) (eq? (car b-val) 'Cons))
                             (let ((ca (cadr b-val))
                                   (cd (caddr b-val)))
                               (if (and (pair? ca) (eq? (car ca) 'Var))
                                   (add-contains-edge! info b-var (cadr ca))
                                   (scan-escapes! ca #f new-scope))
                               (if (and (pair? cd) (eq? (car cd) 'Var))
                                   (add-contains-edge! info b-var (cadr cd))
                                   (scan-escapes! cd #f new-scope))))
                            ((raw-vector-alloc-node? b-val)
                             (scan-escapes! (caddr b-val) #f new-scope))
                            ((and (pair? b-val) (eq? (car b-val) 'MakeVector))
                             (let ((fill (caddr b-val)))
                               (scan-escapes! (cadr b-val) #f new-scope)
                               (if (and (pair? fill) (eq? (car fill) 'Var))
                                   (add-contains-edge! info b-var (cadr fill))
                                   (scan-escapes! fill #f new-scope))))
                            (else
                             (scan-escapes! b-val #f new-scope)))))
                      bindings)
                     (scan-escapes! body tail? new-scope))))

                ((Program)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (let ((new-scope (map car bindings)))
                     (for-each
                      (lambda (b)
                        (let ((b-var (car b))
                              (b-val (cadr b)))
                          (cond
                            ((and (pair? b-val) (eq? (car b-val) 'Cons))
                             (let ((ca (cadr b-val))
                                   (cd (caddr b-val)))
                               (if (and (pair? ca) (eq? (car ca) 'Var))
                                   (add-contains-edge! info b-var (cadr ca))
                                   (scan-escapes! ca #f new-scope))
                               (if (and (pair? cd) (eq? (car cd) 'Var))
                                   (add-contains-edge! info b-var (cadr cd))
                                   (scan-escapes! cd #f new-scope))))
                            ((raw-vector-alloc-node? b-val)
                             (scan-escapes! (caddr b-val) #f new-scope))
                            ((and (pair? b-val) (eq? (car b-val) 'MakeVector))
                             (let ((fill (caddr b-val)))
                               (scan-escapes! (cadr b-val) #f new-scope)
                               (if (and (pair? fill) (eq? (car fill) 'Var))
                                   (add-contains-edge! info b-var (cadr fill))
                                   (scan-escapes! fill #f new-scope))))
                            (else
                             (scan-escapes! b-val #f new-scope)))))
                      bindings)
                     (scan-escapes! body #t new-scope))))

                ((If)
                 (let ((test (cadr node))
                       (then-expr (caddr node))
                       (else-expr (cadddr node)))
                   (scan-escapes! test #f active-scope)
                   (scan-escapes! then-expr tail? active-scope)
                   (scan-escapes! else-expr tail? active-scope)))

                ((Begin)
                 (let ((exprs (if (list? (cadr node)) (cadr node) (cdr node))))
                   (let loop ((es exprs))
                     (cond
                       ((null? es) #f)
                       ((null? (cdr es)) (scan-escapes! (car es) tail? active-scope))
                       (else
                        (scan-escapes! (car es) #f active-scope)
                        (loop (cdr es)))))))

                ((TriggerStackmapDump)
                 ;; Diagnostic safe point: inspects all live stack slots
                 (for-each
                  (lambda (v)
                    (mark-escape! info v 'global-escape worklist-box))
                  active-scope))

                ((Car Cdr VectorLength BytevectorLength StringLength
                  PairP VectorP NullP BooleanP SymbolP IntegerP FlonumP CharP BytevectorP EofObjectP ProcedureP
                  PairQ VectorQ NullQ BooleanQ SymbolQ FixnumQ FlonumQ CharQ BytevectorQ
                  CharToInteger IntegerToChar IntegerToFlonum FlonumToInteger)
                 (let ((arg (cadr node)))
                   (unless (and (pair? arg) (eq? (car arg) 'Var))
                     (scan-escapes! arg #f active-scope))))

                ((VectorRef BytevectorU8Ref StringRefInt BytevectorRef StringRef)
                 (let ((target (cadr node))
                       (idx (caddr node)))
                   (unless (and (pair? target) (eq? (car target) 'Var))
                     (scan-escapes! target #f active-scope))
                   (scan-escapes! idx #f active-scope)))

                ((SetCar SetCdr)
                 (let ((target (cadr node))
                       (val (caddr node)))
                   (scan-escapes! target #f active-scope)
                   (when (and (pair? target) (eq? (car target) 'Var))
                     (mark-escape! info (cadr target) 'global-escape worklist-box))
                   (scan-escapes! val #t active-scope)))

                ((VectorSet BytevectorU8Set StringSetInt VectorSet! BytevectorSet!)
                 (let ((target (cadr node))
                       (idx (caddr node))
                       (val (cadddr node)))
                   (scan-escapes! target #f active-scope)
                   (scan-escapes! idx #f active-scope)
                   (when (and (pair? target) (eq? (car target) 'Var))
                     (mark-escape! info (cadr target) 'global-escape worklist-box))
                   (scan-escapes! val #t active-scope)))

                ((Plus Minus Times Div FlPlus FlMinus FlTimes FlDiv
                  Equal Less Greater LessEqual GreaterEqual
                  FlEqual FlLess FlGreater FlLessEqual FlGreaterEqual
                  Eq Not)
                 (for-each (lambda (arg) (scan-escapes! arg #f active-scope)) (cdr node)))

                ((App)
                 (let ((proc (cadr node))
                       (args (caddr node)))
                   (unless (and (pair? proc) (eq? (car proc) 'Var))
                     (scan-escapes! proc #f active-scope))
                   (if (and (pair? proc) (eq? (car proc) 'Var) (hash-table-exists? proc-params (cadr proc)))
                       (let ((params (hash-table-ref/default proc-params (cadr proc) '())))
                         (let loop ((as args) (ps params))
                           (cond
                             ((and (pair? as) (pair? ps))
                              (let ((a (car as)) (p (car ps)))
                                (if (and (pair? a) (eq? (car a) 'Var))
                                    (add-param-arg-edge! info p (cadr a))
                                    (scan-escapes! a #f active-scope)))
                              (loop (cdr as) (cdr ps)))
                             ((pair? as)
                              (for-each (lambda (arg) (scan-escapes! arg #t active-scope)) as)))))
                       ;; Unknown procedure call: arguments escape
                       (for-each (lambda (arg) (scan-escapes! arg #t active-scope)) args))))

                ((Jump)
                 (let ((proc (cadr node))
                       (args (caddr node)))
                   (unless (and (pair? proc) (eq? (car proc) 'Var))
                     (scan-escapes! proc #f active-scope))
                   (if (and (pair? proc) (eq? (car proc) 'Var) (hash-table-exists? proc-params (cadr proc)))
                       (let ((params (hash-table-ref/default proc-params (cadr proc) '())))
                         (let loop ((as args) (ps params))
                           (when (and (pair? as) (pair? ps))
                             (let ((a (car as)) (p (car ps)))
                               (if (and (pair? a) (eq? (car a) 'Var))
                                   (add-param-arg-edge! info p (cadr a))
                                   (scan-escapes! a #f active-scope)))
                             (loop (cdr as) (cdr ps)))))
                       (for-each (lambda (arg) (scan-escapes! arg #f active-scope)) args))))

                ((CallCC CallDC)
                 (for-each (lambda (arg) (scan-escapes! arg #t active-scope)) (cdr node)))

                ((Raise)
                 (for-each (lambda (arg) (scan-escapes! arg #t active-scope)) (cdr node)))

                ((Lambda)
                 (let ((params (cadr node))
                       (body (caddr node)))
                   (scan-escapes! body #t (append params active-scope))))

                ((LambdaRest)
                 (let ((params (cadr node))
                       (rest (caddr node))
                       (body (cadddr node)))
                   (scan-escapes! body #t (cons rest (append params active-scope)))))

                ((JoinLabel)
                 (let ((params (caddr node))
                       (body (cadddr node)))
                   (scan-escapes! body tail? (append params active-scope))))

                (else
                 (for-each (lambda (child) (scan-escapes! child #f active-scope)) (cdr node)))))))

        ;; Initialize
        (collect-bindings! ast)
        (scan-escapes! ast #t '())

        ;; Pass 3: Fixed-point propagation
        (let loop ()
          (unless (null? (car worklist-box))
            (let* ((item (car (car worklist-box)))
                   (_ (set-car! worklist-box (cdr (car worklist-box))))
                   (status (lookup-var-escape info item)))
              (when (eq? status 'global-escape)
                ;; 1. Propagate to children contained inside item
                (let ((children (hash-table-ref/default (escape-info-contains-ht info) item '())))
                  (for-each
                   (lambda (child)
                     (mark-escape! info child 'global-escape worklist-box))
                   children))
                ;; 2. Propagate to arguments passed to parameter item
                (let ((args (hash-table-ref/default (escape-info-param-args info) item '())))
                  (for-each
                   (lambda (arg)
                     (mark-escape! info arg 'global-escape worklist-box))
                   args)))
              (loop))))

        info))))

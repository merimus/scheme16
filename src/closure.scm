(define-library (closure)
  (export closure-convert)
  (import (scheme base)
          (scheme cxr)
          (srfi 1)
          (scheme list)
          (scheme write)
          (analysis)
          (scheme16 compat)
          (scheme16 ast-utils))
  (begin

    (define (collect-optimized-vars bindings)
      (let loop ((bs bindings) (acc '()))
        (if (null? bs)
            (reverse acc)
            (let* ((b (car bs))
                   (val (cadr b)))
              (if (and (pair? val)
                       (memq (car val) '(Lambda LambdaRest))
                       (not (let ((escaping? (if (eq? (car val) 'Lambda)
                                                 (list-ref val 5)
                                                 (list-ref val 6))))
                              escaping?)))
                  (loop (cdr bs) (cons (car b) acc))
                  (loop (cdr bs) acc))))))

    (define (collect-top-level-proc-names body)
      (letrec ((rec (lambda (node)
                      (cond
                        ((not (pair? node)) '())
                        ((and (symbol? (car node)) (eq? (car node) 'SetVar))
                         (let ((var (cadr node))
                               (val (caddr node)))
                           (if (and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                               (cons var (rec val))
                               (rec val))))
                        (else
                         (append (rec (car node)) (rec (cdr node))))))))
        (rec body)))

    ;; Main entry point of the closure conversion pass
    (define (closure-convert ast)
      (let* ((lifted-procedures-box (list '()))
             (register-lifted! (lambda (proc)
                                 (set-car! lifted-procedures-box (cons proc (car lifted-procedures-box))))))
        (letrec
            ((cc-rec
              (lambda (expr local-procs)
                (cond
                  ((not (pair? expr)) expr)
                  (else
                   (let ((tag (car expr)))
                     (cond
                       ;; 1. Atoms and leaves are returned as is
                       ((memq tag '(Int Flonum Char Bool LitStr LitSym Var Null Void Gensym CommandLine CurrentOutputPort CurrentInputPort TriggerStackmapDump ReadDatum CurrentSecond CurrentJiffy EofObject))
                        expr)

                       ;; 2. Program node
                       ((eq? tag 'Program)
                        (let ((bindings (cadr expr))
                              (body (caddr expr)))
                          (let ((opt-vars (collect-optimized-vars bindings))
                                (top-level-vars (collect-top-level-proc-names body)))
                            (let ((new-local-procs (append opt-vars (append top-level-vars local-procs))))
                              (let ((converted-bindings (map (lambda (b) (list (car b) (cc-rec (cadr b) new-local-procs))) bindings))
                                    (converted-body (cc-rec body new-local-procs)))
                                `(Program ,converted-bindings ,converted-body ,(reverse (car lifted-procedures-box))))))))

                       ;; 3. Let node
                       ((eq? tag 'Let)
                        (let ((bindings (cadr expr))
                              (body (caddr expr)))
                          (let ((opt-vars (collect-optimized-vars bindings)))
                            (let ((new-local-procs (append opt-vars local-procs)))
                              (let ((converted-bindings (map (lambda (b) (list (car b) (cc-rec (cadr b) local-procs))) bindings))
                                    (converted-body (cc-rec body new-local-procs)))
                                `(Let ,converted-bindings ,converted-body))))))

                       ;; 4. Letrec node
                       ((eq? tag 'Letrec)
                        (let ((bindings (cadr expr))
                              (body (caddr expr))
                              (fvs (cadddr expr)))
                          (let ((opt-vars (collect-optimized-vars bindings)))
                            (let ((new-local-procs (append opt-vars local-procs)))
                              (let ((converted-bindings (map (lambda (b) (list (car b) (cc-rec (cadr b) new-local-procs))) bindings))
                                    (converted-body (cc-rec body new-local-procs)))
                                `(Letrec ,converted-bindings ,converted-body ,fvs))))))

                       ;; 5. If node
                       ((eq? tag 'If)
                        (let ((test (cadr expr))
                              (consequent (caddr expr))
                              (alternate (cadddr expr)))
                          `(If ,(cc-rec test local-procs) ,(cc-rec consequent local-procs) ,(cc-rec alternate local-procs))))

                       ;; 6. SetVar node
                       ((eq? tag 'SetVar)
                        (let ((var (cadr expr))
                              (val (caddr expr)))
                          `(SetVar ,var ,(cc-rec val local-procs))))

                       ;; 7. Escaping and Non-escaping Lambdas
                       ((eq? tag 'Lambda)
                        (let ((args (ast-lambda-args expr))
                              (body (ast-lambda-body expr))
                              (fvs (ast-lambda-fvs expr))
                              (word-count (ast-lambda-word-count expr))
                              (escaping? (ast-lambda-escaping? expr))
                              (dbg (ast-lambda-debug-name expr)))
                          (if escaping?
                              ;; Escaping lambda: convert to MakeClosure and lift closed LambdaLabel
                              (let ((label (if dbg (gensym dbg) (gensym)))
                                    (env-var (gensym)))
                                (let* ((dedup-fvs (remove-duplicates fvs))
                                       ;; Build environment mappings: (let ((fv_0 (ClosureRef (Var env) 0)) ...) body)
                                       (env-bindings (let loop ((lst dedup-fvs) (idx 0))
                                                       (if (null? lst)
                                                           '()
                                                           (cons (list (car lst) `(ClosureRef (Var ,env-var) ,idx))
                                                                 (loop (cdr lst) (+ idx 1)))))))
                                  (let ((converted-body (cc-rec body local-procs)))
                                    (let ((closed-body (if (null? env-bindings)
                                                           converted-body
                                                           `(Let ,env-bindings ,converted-body))))
                                      (register-lifted! (if dbg
                                                            (make-ast-lambda-label label env-var args closed-body word-count dbg)
                                                            (make-ast-lambda-label label env-var args closed-body word-count)))
                                      (make-ast-make-closure label (map (lambda (fv) `(Var ,fv)) dedup-fvs))))))
                              ;; Non-escaping lambda: keep as optimized local proc, but recursively process body
                              (if dbg
                                  (make-ast-lambda args (cc-rec body local-procs) fvs word-count escaping? dbg)
                                  (make-ast-lambda args (cc-rec body local-procs) fvs word-count escaping?)))))

                       ;; 8. Escaping and Non-escaping LambdaRest
                       ((eq? tag 'LambdaRest)
                        (let ((fixed-args (ast-lambda-rest-fixed-args expr))
                              (rest-arg (ast-lambda-rest-rest-arg expr))
                              (body (ast-lambda-rest-body expr))
                              (fvs (ast-lambda-rest-fvs expr))
                              (word-count (ast-lambda-rest-word-count expr))
                              (escaping? (ast-lambda-rest-escaping? expr))
                              (dbg (ast-lambda-rest-debug-name expr)))
                          (if escaping?
                              (let ((label (if dbg (gensym dbg) (gensym)))
                                    (env-var (gensym)))
                                (let* ((dedup-fvs (remove-duplicates fvs))
                                       (env-bindings (let loop ((lst dedup-fvs) (idx 0))
                                                       (if (null? lst)
                                                           '()
                                                           (cons (list (car lst) `(ClosureRef (Var ,env-var) ,idx))
                                                                 (loop (cdr lst) (+ idx 1)))))))
                                  (let ((converted-body (cc-rec body local-procs)))
                                    (let ((closed-body (if (null? env-bindings)
                                                           converted-body
                                                           `(Let ,env-bindings ,converted-body))))
                                      (register-lifted! (if dbg
                                                            (make-ast-lambda-rest-label label env-var fixed-args rest-arg closed-body word-count dbg)
                                                            (make-ast-lambda-rest-label label env-var fixed-args rest-arg closed-body word-count)))
                                      (make-ast-make-closure label (map (lambda (fv) `(Var ,fv)) dedup-fvs))))))
                              (if dbg
                                  (make-ast-lambda-rest fixed-args rest-arg (cc-rec body local-procs) fvs word-count escaping? dbg)
                                  (make-ast-lambda-rest fixed-args rest-arg (cc-rec body local-procs) fvs word-count escaping?)))))

                       ;; 9. Applications (generic vs optimized direct calls)
                       ((eq? tag 'App)
                        (let ((proc (ast-app-proc expr))
                              (args (ast-app-args expr)))
                          (let ((converted-proc (cc-rec proc local-procs))
                                (converted-args (map (lambda (x) (cc-rec x local-procs)) args)))
                            (cond
                              ;; If it is a known primitive or a direct call to a variable, we keep it as App
                              ((and (pair? converted-proc) (eq? (car converted-proc) 'Var))
                               (let ((name (cadr converted-proc)))
                                 ;; Check if it is a primitive operator, a standard procedure, or a local optimized procedure
                                 (if (or (memq name local-procs)
                                         (memq name '(+ - * = < > <= >= eq? integer? boolean? symbol? pair? null? char? string? flonum? vector? bytevector?
                                                      allocate-raw-nursery-object make-vector make-bytevector string-append code-color code->string
                                                      vector-ref vector-set! bytevector-u8-ref bytevector-u8-set!
                                                      string-ref string-length char->integer integer->char %bin+ %bin- %bin* %bin= %bin< %bin> %bin<= %bin>=
                                                      %string-append %eof-object sys-exit sys-write sys-read sys-close
                                                      collect-garbage trigger-stackmap-dump call/cc raise guard
                                                      %bignum? %bignum-make %bignum-ref %bignum-set! %bignum-sign %bignum-length bignum-normalize %bignum-abs)))
                                     (make-ast-app converted-proc converted-args)
                                     ;; If it's a regular variable, we classify it as ClosureCall
                                     (make-ast-closure-call converted-proc converted-args))))
                              (else
                               (make-ast-closure-call converted-proc converted-args))))))

                       ;; JoinLabel
                       ((eq? tag 'JoinLabel)
                        (let ((lbl (cadr expr))
                              (params (caddr expr))
                              (body (cadddr expr)))
                          `(JoinLabel ,lbl ,params ,(cc-rec body local-procs))))

                       ;; Jump
                       ((eq? tag 'Jump)
                        (let ((proc (cadr expr))
                              (args (caddr expr)))
                          `(Jump ,proc ,(map (lambda (x) (cc-rec x local-procs)) args))))

                       ;; 10. Fallback for primitives and sequences
                       (else
                         (cons tag (map (lambda (x) (cc-rec x local-procs)) (cdr expr)))))))))))
          (let ((converted-ast (cc-rec ast '())))
            (recalculate-word-counts converted-ast)))))

    (define (align-even n)
      (if (= (remainder n 2) 0) n (+ n 1)))

    (define (recalculate-word-counts ast)
      (cond
        ((not (pair? ast)) ast)
        
        ((or (ast-lambda? ast) (ast-lambda-label? ast))
          (let* ((body (if (ast-lambda? ast) (ast-lambda-body ast) (ast-lambda-label-body ast)))
                 (args (if (ast-lambda? ast) (ast-lambda-args ast) (ast-lambda-label-args ast)))
                 (arg-count (length args))
                 (reg-count (if (< arg-count 6) arg-count 6))
                 (new-body (recalculate-word-counts body))
                 (depth (quotient (- 0 (max-stack-depth new-body 0 '())) 8))
                 (word-count (align-even (+ (+ reg-count 4) depth))))
            (if (ast-lambda? ast)
                (ast-lambda-with-body (ast-lambda-with-word-count ast word-count) new-body)
                (ast-lambda-label-with-body-and-word-count ast new-body word-count))))

        ((or (ast-lambda-rest? ast) (ast-lambda-rest-label? ast))
          (let* ((body (if (ast-lambda-rest? ast) (ast-lambda-rest-body ast) (ast-lambda-rest-label-body ast)))
                 (new-body (recalculate-word-counts body))
                 (depth (quotient (- 0 (max-stack-depth new-body 0 '())) 8))
                 (word-count (align-even (+ 10 depth))))
            (if (ast-lambda-rest? ast)
                (ast-lambda-rest-with-body ast new-body)
                (ast-lambda-rest-label-with-body-and-word-count ast new-body word-count))))
               
        (else
         (cons (recalculate-word-counts (car ast)) (map recalculate-word-counts (cdr ast))))))
  ))

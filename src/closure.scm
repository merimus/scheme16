(define-library (closure)
  (export closure-convert)
  (import (scheme base)
          (scheme cxr)
          (srfi 1)
          (scheme list)
          (scheme write)
          (analysis)
          (scheme16 compat)
          (scheme16 context)
          (scheme16 ast-utils)
          (scheme16 primitives))
  (begin

    (define (extract-base-name str)
      (let ((len (string-length str)))
        (let loop ((i 0))
          (if (>= i len)
              str
              (if (char=? (string-ref str i) #\space)
                  (substring str 0 i)
                  (loop (+ i 1)))))))

    (define (collect-optimized-vars bindings)
      (let loop ((bs bindings) (acc '()))
        (if (null? bs)
            (reverse acc)
            (let* ((b (car bs))
                   (val (cadr b)))
              (if (and (pair? val)
                       (memq (car val) '(Lambda LambdaRest))
                       (not (if (ast-lambda? val)
                                (ast-lambda-escaping? val)
                                (ast-lambda-rest-escaping? val))))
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
                        (let ((bindings (ast-program-bindings expr))
                              (body (ast-program-body expr)))
                          (let ((opt-vars (collect-optimized-vars bindings))
                                (top-level-vars (collect-top-level-proc-names body)))
                            (let ((new-local-procs (append opt-vars (append top-level-vars local-procs))))
                              (let ((converted-bindings (map (lambda (b) (list (car b) (cc-rec (cadr b) new-local-procs))) bindings))
                                    (converted-body (cc-rec body new-local-procs)))
                                (make-ast-program converted-bindings converted-body (reverse (car lifted-procedures-box))))))))

                       ;; 3. Let node
                       ((eq? tag 'Let)
                        (let ((bindings (ast-let-bindings expr))
                              (body (ast-let-body expr)))
                          (let ((opt-vars (collect-optimized-vars bindings)))
                            (let ((new-local-procs (append opt-vars local-procs)))
                              (let ((converted-bindings (map (lambda (b) (list (car b) (cc-rec (cadr b) local-procs))) bindings))
                                    (converted-body (cc-rec body new-local-procs)))
                                (make-ast-let converted-bindings converted-body))))))

                       ;; 4. Letrec node
                       ((eq? tag 'Letrec)
                        (let ((bindings (ast-letrec-bindings expr))
                              (body (ast-letrec-body expr))
                              (fvs (ast-letrec-fvs expr)))
                          (let ((opt-vars (collect-optimized-vars bindings)))
                            (let ((new-local-procs (append opt-vars local-procs)))
                              (let ((converted-bindings (map (lambda (b) (list (car b) (cc-rec (cadr b) new-local-procs))) bindings))
                                    (converted-body (cc-rec body new-local-procs)))
                                (make-ast-letrec converted-bindings converted-body fvs))))))

                       ;; 5. If node
                       ((eq? tag 'If)
                        (make-ast-if (cc-rec (ast-if-test expr) local-procs)
                                     (cc-rec (ast-if-consequent expr) local-procs)
                                     (cc-rec (ast-if-alternate expr) local-procs)))

                       ;; 6. SetVar node
                       ((eq? tag 'SetVar)
                        (make-ast-setvar (ast-setvar-var expr)
                                         (cc-rec (ast-setvar-val expr) local-procs)))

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
                              (let* ((c-sym (and dbg
                                                 (let* ((base (extract-base-name dbg))
                                                        (sym (string->symbol base)))
                                                   (get-proc-c-export sym))))
                                     (label (if c-sym (string->symbol c-sym) (if dbg (gensym dbg) (gensym))))
                                     (env-var (gensym)))
                                (when c-sym
                                  (export-proc-c-symbol! label c-sym))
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
                                                           (make-ast-let env-bindings converted-body))))
                                      (register-lifted! (if dbg
                                                            (make-ast-lambda-label label env-var args closed-body word-count dbg)
                                                            (make-ast-lambda-label label env-var args closed-body word-count)))
                                      (make-ast-make-closure label (map (lambda (fv) (make-ast-var fv)) dedup-fvs))))))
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
                              (let* ((c-sym (and dbg
                                                 (let* ((base (extract-base-name dbg))
                                                        (sym (string->symbol base)))
                                                   (get-proc-c-export sym))))
                                     (label (if c-sym (string->symbol c-sym) (if dbg (gensym dbg) (gensym))))
                                     (env-var (gensym)))
                                (when c-sym
                                  (export-proc-c-symbol! label c-sym))
                                (let* ((dedup-fvs (remove-duplicates fvs))
                                       (env-bindings (let loop ((lst dedup-fvs) (idx 0))
                                                       (if (null? lst)
                                                           '()
                                                           (cons (list (car lst) `(ClosureRef (Var ,env-var) ,idx))
                                                                 (loop (cdr lst) (+ idx 1)))))))
                                  (let ((converted-body (cc-rec body local-procs)))
                                    (let ((closed-body (if (null? env-bindings)
                                                           converted-body
                                                           (make-ast-let env-bindings converted-body))))
                                      (register-lifted! (if dbg
                                                            (make-ast-lambda-rest-label label env-var fixed-args rest-arg closed-body word-count dbg)
                                                            (make-ast-lambda-rest-label label env-var fixed-args rest-arg closed-body word-count)))
                                      (make-ast-make-closure label (map (lambda (fv) (make-ast-var fv)) dedup-fvs))))))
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
                              ((ast-var? converted-proc)
                               (let ((name (ast-var-name converted-proc)))
                                 ;; Check if it is a primitive operator, a standard procedure, or a local optimized procedure
                                  (if (or (memq name local-procs)
                                          (direct-call-operator? name))
                                      (make-ast-app converted-proc converted-args)
                                      ;; If it's a regular variable, we classify it as ClosureCall
                                      (make-ast-closure-call converted-proc converted-args))))
                              (else
                               (make-ast-closure-call converted-proc converted-args))))))

                       ;; JoinLabel
                       ((eq? tag 'JoinLabel)
                        (make-ast-join-label (ast-join-label-name expr)
                                             (ast-join-label-params expr)
                                             (cc-rec (ast-join-label-body expr) local-procs)))

                       ;; Jump
                       ((eq? tag 'Jump)
                        (make-ast-jump (ast-jump-target expr)
                                       (map (lambda (x) (cc-rec x local-procs)) (ast-jump-args expr))))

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
                (ast-lambda-rest-with-body (ast-lambda-rest-with-word-count ast word-count) new-body)
                (ast-lambda-rest-label-with-body-and-word-count ast new-body word-count))))
               
        (else
         (cons (recalculate-word-counts (car ast)) (map recalculate-word-counts (cdr ast))))))
  ))

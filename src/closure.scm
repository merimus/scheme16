(define-library (closure)
  (export closure-convert)
  (import (scheme base)
          (scheme cxr)
          (srfi 1)
          (scheme list)
          (analysis)
          (scheme16 compat))
  (begin
    (define (remove-duplicates lst)
      (cond
        ((null? lst) '())
        ((memq (car lst) (cdr lst)) (remove-duplicates (cdr lst)))
        (else (cons (car lst) (remove-duplicates (cdr lst))))))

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
                          (let ((opt-vars (collect-optimized-vars bindings)))
                            (let ((new-local-procs (append opt-vars local-procs)))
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
                        (let ((args (cadr expr))
                              (body (caddr expr))
                              (fvs (cadddr expr))
                              (word-count (list-ref expr 4))
                              (escaping? (list-ref expr 5)))
                          (if escaping?
                              ;; Escaping lambda: convert to MakeClosure and lift closed LambdaLabel
                              (let ((label (gensym))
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
                                      (register-lifted! `(LambdaLabel ,label ,env-var ,args ,closed-body ,word-count))
                                      `(MakeClosure ,label ,(map (lambda (fv) `(Var ,fv)) dedup-fvs))))))
                              ;; Non-escaping lambda: keep as optimized local proc, but recursively process body
                              `(Lambda ,args ,(cc-rec body local-procs) ,fvs ,word-count ,escaping?))))

                       ;; 8. Escaping and Non-escaping LambdaRest
                       ((eq? tag 'LambdaRest)
                        (let ((fixed-args (cadr expr))
                              (rest-arg (caddr expr))
                              (body (cadddr expr))
                              (fvs (list-ref expr 4))
                              (word-count (list-ref expr 5))
                              (escaping? (list-ref expr 6)))
                          (if escaping?
                              (let ((label (gensym))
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
                                      (register-lifted! `(LambdaRestLabel ,label ,env-var ,fixed-args ,rest-arg ,closed-body ,word-count))
                                      `(MakeClosure ,label ,(map (lambda (fv) `(Var ,fv)) dedup-fvs))))))
                              `(LambdaRest ,fixed-args ,rest-arg ,(cc-rec body local-procs) ,fvs ,word-count ,escaping?))))

                       ;; 9. Applications (generic vs optimized direct calls)
                       ((eq? tag 'App)
                        (let ((proc (cadr expr))
                              (args (caddr expr)))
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
                                                      collect-garbage trigger-stackmap-dump call/cc raise guard)))
                                     `(App ,converted-proc ,converted-args)
                                     ;; If it's a regular variable, we classify it as ClosureCall
                                     `(ClosureCall ,converted-proc ,converted-args))))
                              (else
                               `(ClosureCall ,converted-proc ,converted-args))))))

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
        
        ((or (eq? (car ast) 'Lambda) (eq? (car ast) 'LambdaLabel))
         (let* ((body (if (eq? (car ast) 'Lambda) (caddr ast) (list-ref ast 4)))
                (new-body (recalculate-word-counts body))
                (depth (quotient (- 0 (max-stack-depth new-body 0)) 8))
                (word-count (align-even (+ 8 depth))))
           (if (eq? (car ast) 'Lambda)
               `(Lambda ,(cadr ast) ,new-body ,(cadddr ast) ,word-count ,(list-ref ast 5))
               `(LambdaLabel ,(cadr ast) ,(caddr ast) ,(cadddr ast) ,new-body ,word-count))))

        ((or (eq? (car ast) 'LambdaRest) (eq? (car ast) 'LambdaRestLabel))
         (let* ((body (if (eq? (car ast) 'LambdaRest) (cadddr ast) (list-ref ast 5)))
                (new-body (recalculate-word-counts body))
                (depth (quotient (- 0 (max-stack-depth new-body 0)) 8))
                (word-count (align-even (+ 8 depth))))
           (if (eq? (car ast) 'LambdaRest)
               `(LambdaRest ,(cadr ast) ,(caddr ast) ,new-body ,(list-ref ast 4) ,word-count ,(list-ref ast 6))
               `(LambdaRestLabel ,(cadr ast) ,(caddr ast) ,(cadddr ast) ,(list-ref ast 4) ,new-body ,word-count))))
               
        (else
         (cons (recalculate-word-counts (car ast)) (map recalculate-word-counts (cdr ast))))))
  ))

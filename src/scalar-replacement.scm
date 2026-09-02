;;; Scheme16 Scalar Replacement of Aggregates (SRA)
(define-library (scalar-replacement)
  (export scalar-replace-ast
          pair-contains-tag?)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (srfi 1)
          (srfi 69)
          (escape-analysis)
          (scheme16 stats)
          (scheme16 compat))
  (begin

    (define (pair-contains-tag? tree target-tag)
      (cond
        ((not (pair? tree)) #f)
        ((eq? (car tree) target-tag) #t)
        (else
         (or (pair-contains-tag? (car tree) target-tag)
             (pair-contains-tag? (cdr tree) target-tag)))))

    ;; Structure of SRA entry:
    ;; For pair: ('pair car-sym cdr-sym)
    ;; For vector: ('vector size (sym0 sym1 ...))
    (define (sra-entry-kind entry) (car entry))
    (define (sra-pair-car entry) (cadr entry))
    (define (sra-pair-cdr entry) (caddr entry))
    (define (sra-vector-size entry) (cadr entry))
    (define (sra-vector-slots entry) (caddr entry))

    ;; Transform AST by replacing aggregate allocations with scalar variables
    (define (scalar-replace-ast ast)
      (let ((escape-info (analyze-escapes ast)))

        (define (transform node sra-env)
          (if (not (pair? node))
              node
              (let ((tag (car node)))
                (case tag
                  ((Let)
                   (let ((bindings (cadr node))
                         (body (caddr node)))
                     (let loop-bindings ((bs bindings)
                                         (new-bs '())
                                         (curr-sra sra-env))
                       (if (null? bs)
                           (list 'Let (reverse new-bs) (transform body curr-sra))
                           (let* ((b (car bs))
                                  (var (car b))
                                  (val (cadr b)))
                             (cond
                               ;; SRA Candidate: Non-escaping Pair
                               ((and (var-no-escape? escape-info var)
                                     (pair? val)
                                     (eq? (car val) 'Cons))
                                (when (stats-enabled?) (stats-increment-sra-scalar!))
                                (let* ((car-sym (gensym (string-append (symbol->string var) "$car")))
                                       (cdr-sym (gensym (string-append (symbol->string var) "$cdr")))
                                       (car-val (transform (cadr val) curr-sra))
                                       (cdr-val (transform (caddr val) curr-sra))
                                       (next-sra (cons (cons var (list 'pair car-sym cdr-sym)) curr-sra)))
                                  (loop-bindings
                                   (cdr bs)
                                   (cons (list cdr-sym cdr-val)
                                         (cons (list car-sym car-val) new-bs))
                                   next-sra)))

                               ;; SRA Candidate: Non-escaping small Vector
                               ((and (var-no-escape? escape-info var)
                                     (pair? val)
                                     (eq? (car val) 'MakeVector)
                                     (pair? (cadr val))
                                     (eq? (car (cadr val)) 'Int)
                                     (<= (cadr (cadr val)) 8))
                                (when (stats-enabled?) (stats-increment-sra-scalar!))
                                (let* ((size (cadr (cadr val)))
                                       (fill-val (transform (caddr val) curr-sra))
                                       (slot-syms
                                        (let loop-slots ((i 0) (acc '()))
                                          (if (= i size)
                                              (reverse acc)
                                              (loop-slots
                                               (+ i 1)
                                               (cons (gensym (string-append (symbol->string var) "$" (number->string i)))
                                                     acc))))))
                                  (let ((vec-bindings (map (lambda (sym) (list sym fill-val)) slot-syms))
                                        (next-sra (cons (cons var (list 'vector size slot-syms)) curr-sra)))
                                    (loop-bindings
                                     (cdr bs)
                                     (append (reverse vec-bindings) new-bs)
                                     next-sra))))

                               (else
                                (loop-bindings
                                 (cdr bs)
                                 (cons (list var (transform val curr-sra)) new-bs)
                                 curr-sra))))))))

                  ((Car)
                   (let ((target (cadr node)))
                     (if (and (pair? target) (eq? (car target) 'Var))
                         (let ((entry (assq (cadr target) sra-env)))
                           (if (and entry (eq? (sra-entry-kind (cdr entry)) 'pair))
                               (list 'Var (sra-pair-car (cdr entry)))
                               (list 'Car (transform target sra-env))))
                         (list 'Car (transform target sra-env)))))

                  ((Cdr)
                   (let ((target (cadr node)))
                     (if (and (pair? target) (eq? (car target) 'Var))
                         (let ((entry (assq (cadr target) sra-env)))
                           (if (and entry (eq? (sra-entry-kind (cdr entry)) 'pair))
                               (list 'Var (sra-pair-cdr (cdr entry)))
                               (list 'Cdr (transform target sra-env))))
                         (list 'Cdr (transform target sra-env)))))

                  ((PairQ)
                   (let ((target (cadr node)))
                     (if (and (pair? target) (eq? (car target) 'Var))
                         (let ((entry (assq (cadr target) sra-env)))
                           (if (and entry (eq? (sra-entry-kind (cdr entry)) 'pair))
                               '(Bool #t)
                               (list 'PairQ (transform target sra-env))))
                         (list 'PairQ (transform target sra-env)))))

                  ((VectorRef)
                   (let ((target (cadr node))
                         (idx (caddr node)))
                     (if (and (pair? target) (eq? (car target) 'Var)
                              (pair? idx) (eq? (car idx) 'Int))
                         (let ((entry (assq (cadr target) sra-env))
                               (i (cadr idx)))
                           (if (and entry (eq? (sra-entry-kind (cdr entry)) 'vector) (< i (sra-vector-size (cdr entry))))
                               (list 'Var (list-ref (sra-vector-slots (cdr entry)) i))
                               (list 'VectorRef (transform target sra-env) (transform idx sra-env))))
                         (list 'VectorRef (transform target sra-env) (transform idx sra-env)))))

                  ((VectorLength)
                   (let ((target (cadr node)))
                     (if (and (pair? target) (eq? (car target) 'Var))
                         (let ((entry (assq (cadr target) sra-env)))
                           (if (and entry (eq? (sra-entry-kind (cdr entry)) 'vector))
                               (list 'Int (sra-vector-size (cdr entry)))
                               (list 'VectorLength (transform target sra-env))))
                         (list 'VectorLength (transform target sra-env)))))

                  ((VectorQ)
                   (let ((target (cadr node)))
                     (if (and (pair? target) (eq? (car target) 'Var))
                         (let ((entry (assq (cadr target) sra-env)))
                           (if (and entry (eq? (sra-entry-kind (cdr entry)) 'vector))
                               '(Bool #t)
                               (list 'VectorQ (transform target sra-env))))
                         (list 'VectorQ (transform target sra-env)))))

                  ((Begin)
                   (let ((exprs (if (list? (cadr node)) (cadr node) (cdr node))))
                     (cons 'Begin (list (map (lambda (e) (transform e sra-env)) exprs)))))

                  ((If)
                   (list 'If (transform (cadr node) sra-env)
                             (transform (caddr node) sra-env)
                             (transform (cadddr node) sra-env)))

                  ((Program)
                   (list 'Program
                         (map (lambda (b) (list (car b) (transform (cadr b) sra-env))) (cadr node))
                         (transform (caddr node) sra-env)))

                  ((Letrec)
                   (list 'Letrec
                         (map (lambda (b) (list (car b) (transform (cadr b) sra-env))) (cadr node))
                         (transform (caddr node) sra-env)))

                  ((Lambda)
                   (list 'Lambda
                         (cadr node)
                         (transform (caddr node) sra-env)
                         (if (> (length node) 3) (cadddr node) '())
                         (if (> (length node) 4) (list-ref node 4) 0)
                         (if (> (length node) 5) (list-ref node 5) #f)))

                  ((LambdaRest)
                   (list 'LambdaRest
                         (cadr node)
                         (caddr node)
                         (transform (cadddr node) sra-env)
                         (if (> (length node) 4) (list-ref node 4) '())
                         (if (> (length node) 5) (list-ref node 5) 0)
                         (if (> (length node) 6) (list-ref node 6) #f)))

                  ((JoinLabel)
                   (list 'JoinLabel (cadr node) (caddr node) (transform (cadddr node) sra-env)))

                  ((App)
                   (list 'App (transform (cadr node) sra-env)
                              (map (lambda (a) (transform a sra-env)) (caddr node))))

                  ((Jump)
                   (list 'Jump (transform (cadr node) sra-env)
                               (map (lambda (a) (transform a sra-env)) (caddr node))))

                  (else
                   (cons tag (map (lambda (c) (transform c sra-env)) (cdr node))))))))

        (transform ast '())))))

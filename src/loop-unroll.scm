;;; Scheme16 Loop Unrolling Optimization
(define-library (loop-unroll)
  (export loop-unroll-ast
          unrolled-has-jump?)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (srfi 1)
          (srfi 69)
          (scheme16 compat))
  (begin

    (define (unrolled-has-jump? tree target-lbl)
      (cond
        ((not (pair? tree)) #f)
        ((and (eq? (car tree) 'Jump)
              (pair? (cdr tree))
              (pair? (cadr tree))
              (eq? (car (cadr tree)) 'Var)
              (pair? (cdr (cadr tree)))
              (eq? (cadr (cadr tree)) target-lbl))
         #t)
        (else
         (or (unrolled-has-jump? (car tree) target-lbl)
             (unrolled-has-jump? (cdr tree) target-lbl)))))

    ;; Multiple variable simultaneous substitution
    (define (subst-vars tree var-subst-alist)
      (cond
        ((not (pair? tree)) tree)
        ((and (eq? (car tree) 'Var) (pair? (cdr tree)))
         (let ((pair (assq (cadr tree) var-subst-alist)))
           (if pair (cdr pair) tree)))
        (else
         (cons (car tree)
               (map (lambda (child) (subst-vars child var-subst-alist)) (cdr tree))))))

    (define (try-unroll-letrec-loop bindings body transform-fn)
      (if (not (and (list? bindings)
                    (= (length bindings) 1)
                    (pair? (car bindings))
                    (pair? (cdr (car bindings)))
                    (pair? (cadr (car bindings)))
                    (eq? (car (cadr (car bindings))) 'JoinLabel)
                    (pair? (cdr (cadr (car bindings))))
                    (pair? body)
                    (eq? (car body) 'Jump)
                    (pair? (cdr body))
                    (pair? (cadr body))
                    (eq? (car (cadr body)) 'Var)
                    (pair? (cdr (cadr body)))
                    (eq? (cadr (cadr body)) (cadr (cadr (car bindings))))
                    (pair? (cddr body))))
          #f
          (let* ((loop-def (car bindings))
                 (loop-var (car loop-def))
                 (join-node (cadr loop-def))
                 (loop-lbl (cadr join-node))
                 (params (caddr join-node))
                 (lbody (cadddr join-node))
                 (init-args (caddr body)))
            (if (not (and (list? params)
                          (>= (length params) 1)
                          (pair? lbody)
                          (eq? (car lbody) 'If)
                          (pair? (cdr lbody))
                          (pair? (cddr lbody))
                          (pair? (cdddr lbody))
                          (let ((test (cadr lbody))
                                (then-branch (caddr lbody)))
                            (and (pair? test)
                                 (eq? (car test) 'Less)
                                 (pair? (cdr test))
                                 (pair? (cddr test))
                                 (pair? (cadr test))
                                 (eq? (car (cadr test)) 'Var)
                                 (pair? (cdr (cadr test)))
                                 (eq? (cadr (cadr test)) (car params))
                                 (pair? (caddr test))
                                 (eq? (car (caddr test)) 'Int)
                                 (pair? (cdr (caddr test)))
                                 (pair? then-branch)
                                 (eq? (car then-branch) 'Jump)
                                 (pair? (cddr then-branch))
                                 (pair? init-args)
                                 (pair? (car init-args))
                                 (eq? (car (car init-args)) 'Int)
                                 (pair? (cdr (car init-args)))))))
                #f
                (let* ((i-param (car params))
                       (acc-params (cdr params))
                       (test (cadr lbody))
                       (limit-n (cadr (caddr test)))
                       (start-i (cadr (car init-args)))
                       (init-accs (cdr init-args))
                       (then-jump (caddr lbody))
                       (jump-args (caddr then-jump))
                       (step-expr (if (pair? jump-args) (car jump-args) #f))
                       (next-acc-exprs (if (pair? jump-args) (cdr jump-args) '()))
                       (step-val
                        (if (and (pair? step-expr)
                                 (eq? (car step-expr) 'Plus)
                                 (pair? (cddr step-expr))
                                 (pair? (caddr step-expr))
                                 (eq? (car (caddr step-expr)) 'Int)
                                 (pair? (cdr (caddr step-expr))))
                            (cadr (caddr step-expr))
                            1))
                       (exit-expr (cadddr lbody)))
                  (let* ((trip-count (if (<= limit-n start-i)
                                         0
                                         (quotient (+ (- limit-n start-i) (- step-val 1)) step-val))))
                    (if (or (<= trip-count 0) (> trip-count 4))
                        #f
                        ;; Fully unroll trip-count iterations!
                        (let loop-unroll ((iter 0)
                                          (curr-i start-i)
                                          (curr-acc-bindings
                                           (map (lambda (p a) (list p a)) acc-params init-accs)))
                          (if (= iter trip-count)
                              (list 'Let curr-acc-bindings
                                    (subst-vars exit-expr (cons (cons i-param (list 'Int curr-i)) '())))
                              (let* ((i-subst (cons (cons i-param (list 'Int curr-i)) '()))
                                     (new-acc-vals
                                      (map (lambda (e) (subst-vars e i-subst)) next-acc-exprs))
                                     (temp-acc-bindings
                                      (map (lambda (p val)
                                             (list (gensym (symbol->string p)) val))
                                           acc-params new-acc-vals))
                                     (next-acc-bindings
                                      (map (lambda (p tb) (list p (list 'Var (car tb))))
                                           acc-params temp-acc-bindings)))
                                (list 'Let curr-acc-bindings
                                      (list 'Let temp-acc-bindings
                                            (loop-unroll (+ iter 1)
                                                         (+ curr-i step-val)
                                                         next-acc-bindings)))))))))))))

    ;; Transform AST by unrolling small constant-iteration loops
    (define (loop-unroll-ast ast)
      (define (transform node)
        (if (not (pair? node))
            node
            (let ((tag (car node)))
              (cond
                ((eq? tag 'Letrec)
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (let ((unrolled (try-unroll-letrec-loop bindings body transform)))
                     (if unrolled
                         unrolled
                         (list 'Letrec
                               (map (lambda (b) (list (car b) (transform (cadr b)))) bindings)
                               (transform body))))))
                (else
                 (cons tag (map transform (cdr node))))))))

      (transform ast))))

(import (scheme base)
        (scheme write)
        (scheme cxr)
        (srfi 1)
        (parse)
        (desugar)
        (simplify)
        (contify)
        (anf)
        (analysis))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
         (display (string-append "FAIL: " name "\n"))
         (display "  Expected: ") (write expected) (newline)
         (display "  Actual:   ") (write actual) (newline)
         (error 'test_failed name))))

(define (assert-true val msg)
  (if (not val)
      (begin
        (display "FAIL: ")
        (display msg)
        (newline)
        (error "assertion failed" msg))
      #t))

(define (compile-and-analyze-purity source)
  (let* ((parsed (desugar-ast (parse source)))
         (alphatized (alpha-convert parsed '()))
         (simplified (simplify-ast alphatized))
         (anf-ast (ast->anf simplified)))
    (analyze-escapes! anf-ast)
    (analyze-purity! anf-ast)
    anf-ast))

(define (find-proc-by-predicate pred ast)
  (cond
    ((not (pair? ast)) #f)
    ((eq? (car ast) 'Letrec)
     (let ((bindings (cadr ast)))
       (or (any (lambda (b)
                  (let ((var (car b))
                        (val (cadr b)))
                    (if (pred val)
                        var
                        #f)))
                bindings)
           (find-proc-by-predicate pred (caddr ast)))))
    (else
     (any (lambda (x) (find-proc-by-predicate pred x)) ast))))

(define (run-tests)
  (display "=== Running Purity Analysis Tests ===")
  (newline)

  ;; 1. Simple pure arithmetic procedure
  (let* ((ast (compile-and-analyze-purity
               '(Program ()
                         (letrec ((pure-add (lambda (x y) (+ x y))))
                           (pure-add 1 2)))))
         (pure-add-sym (find-proc-by-predicate
                        (lambda (val)
                          (and (pair? val) (eq? (car val) 'Lambda) (eq? (car (caddr val)) 'Plus)))
                        ast)))
    (assert-true pure-add-sym "Found pure-add symbol")
    (test-equal? "pure-add is pure" #t (procedure-pure? pure-add-sym)))

  ;; 2. Impure mutation procedure
  (let* ((ast (compile-and-analyze-purity
               '(Program ()
                         (letrec ((impure-mut (lambda (p v) (set-car! p v))))
                           (impure-mut '() 5)))))
         (impure-mut-sym (find-proc-by-predicate
                          (lambda (val)
                            (and (pair? val) (eq? (car val) 'Lambda) (eq? (car (caddr val)) 'SetCar)))
                          ast)))
    (assert-true impure-mut-sym "Found impure-mut symbol")
    (test-equal? "impure-mut is impure" #f (procedure-pure? impure-mut-sym)))

  ;; 3. Transient purity (calling pure)
  (let* ((ast (compile-and-analyze-purity
               '(Program ()
                         (letrec ((add-wrapper (lambda (a b) (pure-add-helper a b)))
                                  (pure-add-helper (lambda (x y) (+ x y))))
                           (add-wrapper 10 20)))))
         (add-wrapper-sym (find-proc-by-predicate
                           (lambda (val)
                             (and (pair? val) (eq? (car val) 'Lambda)
                                  (let ((body (caddr val)))
                                    (and (eq? (car body) 'App)
                                         (let ((op (cadr body)))
                                           (and (eq? (car op) 'Var)
                                                (not (memq (cadr op) '(+ - * / < > = <= >= eq? %bin+ %bin- %bin* %bin<= %bin>= %bin= %bin< %bin>)))))))))
                           ast)))
    (assert-true add-wrapper-sym "Found add-wrapper symbol")
    (test-equal? "add-wrapper is pure" #t (procedure-pure? add-wrapper-sym)))

  ;; 4. Transient impurity (calling impure)
  (let* ((ast (compile-and-analyze-purity
               '(Program ()
                         (letrec ((mut-wrapper (lambda (p) (impure-mut-helper p 42)))
                                  (impure-mut-helper (lambda (x v) (set-car! x v))))
                           (mut-wrapper '())))))
         (mut-wrapper-sym (find-proc-by-predicate
                           (lambda (val)
                             (and (pair? val) (eq? (car val) 'Lambda)
                                  (let ((body (caddr val)))
                                    (and (eq? (car body) 'App)
                                         (let ((op (cadr body)))
                                           (and (eq? (car op) 'Var)
                                                (not (memq (cadr op) '(+ - * / < > = <= >= eq? %bin+ %bin- %bin* %bin<= %bin>= %bin= %bin< %bin>)))))))))
                           ast)))
    (assert-true mut-wrapper-sym "Found mut-wrapper symbol")
    (test-equal? "mut-wrapper is impure" #f (procedure-pure? mut-wrapper-sym)))

  (display "All purity analysis tests passed successfully!\n"))

(run-tests)

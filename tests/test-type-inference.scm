(import (scheme base)
        (scheme write)
        (scheme cxr)
        (type-inference)
        (parse)
        (simplify))

(define (assert-true val msg)
  (if (not val)
      (begin
        (display "FAIL: ")
        (display msg)
        (newline)
        (error "assertion failed" msg))
      #t))

(define (assert-equal? val1 val2 msg)
  (if (not (equal? val1 val2))
      (begin
        (display "FAIL: ")
        (display msg)
        (display " (expected ")
        (write val2)
        (display ", got ")
        (write val1)
        (display ")")
        (newline)
        (error "assertion failed" msg))
      #t))

(define (run-tests)
  (display "=== Running Type Inference Unit Tests ===")
  (newline)

  ;; 1. Test Type Lattice Operations
  (assert-true (type-subtype? type-fixnum type-top) "Fixnum is subtype of Top")
  (assert-true (type-subtype? type-bot type-fixnum) "Bot is subtype of Fixnum")
  (assert-true (not (type-subtype? type-fixnum type-flonum)) "Fixnum is not subtype of Flonum")
  (assert-true (type-subtype? (type-union type-fixnum type-flonum) type-top) "Union is subtype of Top")
  (assert-true (type-subtype? type-fixnum (type-union type-fixnum type-flonum)) "Fixnum is subtype of Union")
  
  (assert-equal? (type-intersection type-fixnum (type-union type-fixnum type-flonum))
                 type-fixnum
                 "Intersection of Fixnum and Union is Fixnum")
                 
  (assert-equal? (type-difference (type-union type-fixnum type-flonum) type-flonum)
                 type-fixnum
                 "Difference of Union and Flonum is Fixnum")

  ;; 2. Test Type Propagation on Literals
  (assert-equal? (type-of-literal (parse '1)) type-fixnum "Literal 1 is Fixnum")
  (assert-equal? (type-of-literal (parse '1.5)) type-flonum "Literal 1.5 is Flonum")
  (assert-equal? (type-of-literal (parse '#t)) type-boolean "Literal #t is Boolean")
  (assert-equal? (type-of-literal (parse '"hello")) type-string "Literal \"hello\" is String")

  ;; 3. Test Type Inference on Expressions
  (assert-equal? (infer-types-expr (parse '1) '()) type-fixnum "Expr 1 is Fixnum")
  (assert-equal? (infer-types-expr (parse 'x) `((x . ,type-fixnum))) type-fixnum "Var x bound to Fixnum")
  
  (let ((let-expr (parse '(let ((x 1) (y 2.5)) x))))
    (assert-equal? (infer-types-expr let-expr '()) type-fixnum "Let body returning x (Fixnum)"))
  
  (let ((if-expr (parse '(if #t 1 2.5))))
    (assert-equal? (infer-types-expr if-expr '()) (type-union type-fixnum type-flonum) "If returning union of Fixnum and Flonum"))

  ;; 4. Test Simplification & Specialization
  
  ;; A. Basic Fixnum Addition Specialization
  (let* ((input (parse '(let ((x 1) (y 2)) (+ x y))))
         (output (simplify-ast input)))
    (assert-equal? output
                   '(Let ((x (Int 1)) (y (Int 2)))
                      (Plus (Var x) (Var y)))
                   "Specializes (+ x y) to Plus when both are Fixnums"))

  ;; B. Basic Flonum Addition Specialization
  (let* ((input (parse '(let ((x 1.5) (y 2.5)) (+ x y))))
         (output (simplify-ast input)))
    (assert-equal? output
                   '(Let ((x (Flonum 1.5)) (y (Flonum 2.5)))
                      (FlPlus (Var x) (Var y)))
                   "Specializes (+ x y) to FlPlus when both are Flonums"))

  ;; C. Mixed Type Addition (specializes to FlPlus with IntegerToFlonum coercion)
  (let* ((input (parse '(let ((x 1) (y 2.5)) (+ x y))))
         (output (simplify-ast input)))
    (assert-equal? output
                   '(Let ((x (Int 1)) (y (Flonum 2.5)))
                      (FlPlus (IntegerToFlonum (Var x)) (Var y)))
                   "Specializes mixed addition to FlPlus with coercion"))

  ;; D. Multi-argument Addition Folding & Specialization
  (let* ((input (parse '(let ((x 1) (y 2) (z 3)) (+ x y z))))
         (output (simplify-ast input)))
    (assert-equal? output
                   '(Let ((x (Int 1)) (y (Int 2)) (z (Int 3)))
                      (Plus (Plus (Var x) (Var y)) (Var z)))
                   "Folds and specializes multi-argument (+ x y z) to nested Plus"))

  ;; E. Flow-Sensitive Fixnum Specialization in Consequent
  (let* ((input (parse '(lambda (x) (if (integer? x) (+ x 1) 0))))
         (output (simplify-ast input)))
    (assert-equal? (caddr (caddr output)) ; the consequent branch of the If
                   '(Plus (Var x) (Int 1))
                   "Flow-sensitively specializes (+ x 1) to Plus in consequent after integer? check"))

  ;; F. Flow-Sensitive Flonum Specialization in Consequent
  (let* ((input (parse '(lambda (x) (if (flonum? x) (+ x 1.5) 0.0))))
         (output (simplify-ast input)))
    (assert-equal? (caddr (caddr output))
                   '(FlPlus (Var x) (Flonum 1.5))
                   "Flow-sensitively specializes (+ x 1.5) to FlPlus in consequent after flonum? check"))

  ;; G. Flow-Sensitive Union Type Refinement in Consequent and Alternate
  (let* ((input (parse '(let ((x (if #t 1 1.5)))
                          (if (integer? x)
                              (+ x 1)
                              (+ x 1.5)))))
         (output (simplify-ast input)))
    (let ((if-expr (caddr output)))
      (assert-equal? (caddr if-expr) ; consequent
                     '(Plus (Var x) (Int 1))
                     "Flow-sensitively refines union to Fixnum in consequent")
      (assert-equal? (cadddr if-expr) ; alternate
                     '(FlPlus (Var x) (Flonum 1.5))
                     "Flow-sensitively refines union to Flonum in alternate by subtracting Fixnum")))

  ;; H. Loop Parameter Type Inference and Specialization (Phase 3)
  (let* ((input (parse '(lambda ()
                          (letrec ((loop (lambda (i)
                                           (if (%bin< i 100)
                                               (loop (%bin+ i 1))
                                               #f))))
                            (loop 0)))))
         (output (simplify-ast input)))
    (let ((letrec-expr (caddr output)))
      (let ((loop-def (cadr (car (cadr letrec-expr))))) ; the loop lambda definition
        (let ((body (caddr loop-def))) ; the loop body (If ...)
          (assert-true (pair? body) "loop body is a pair")
          ;; Verify that the comparison (< i 100) is specialized to Less
          (assert-equal? (car (cadr body)) 'Less "loop condition specialized to Less")
          ;; Verify that the recursive call (loop (+ i 1)) has specialized Plus
          (let ((rec-call (caddr body))) ; the consequent: (App (Var loop) ((Plus ...)))
            (let ((arg (car (caddr rec-call))))
              (assert-equal? (car arg) 'Plus "loop increment specialized to Plus")))))))

  ;; I. Test infer-and-collect-var-types
  (let* ((ast (parse '(let ((x 1) (y 2.5))
                        (if x
                            (let ((z (%bin+ x 2)))
                              z)
                            y))))
         (var-types (infer-and-collect-var-types ast)))
    (assert-equal? (cdr (assq 'x var-types)) type-fixnum "x is Fixnum")
    (assert-equal? (cdr (assq 'y var-types)) type-flonum "y is Flonum")
    (assert-equal? (cdr (assq 'z var-types)) type-integer "z is Integer"))

  ;; J. Test Phase 4 Primitive Signatures
  (let* ((ast (parse '(let ((len (lib_scheme_base_string-length "hello"))
                            (code (lib_scheme_base_char->integer #\a))
                            (val (integer->flonum 10)))
                        (+ len code))))
         (var-types (infer-and-collect-var-types ast)))
    (assert-equal? (cdr (assq 'len var-types)) type-fixnum "len is Fixnum")
    (assert-equal? (cdr (assq 'code var-types)) type-fixnum "code is Fixnum")
    (assert-equal? (cdr (assq 'val var-types)) type-flonum "val is Flonum"))

  ;; K. Test Vector Type Parameterization
  (let ((vec-fl '(fixnum (vector . (flonum))))
        (vec-fix '(fixnum (vector . (fixnum)))))
    (assert-true (type-subtype? '((vector . (flonum))) type-vector) "Vector of flonum is subtype of generic vector")
    (assert-true (type-subtype? '((vector . (flonum))) '((vector . (flonum boolean)))) "Vector of flonum is subtype of Vector of flonum or boolean")
    (assert-true (type-equal? (type-union '((vector . (flonum))) '((vector . (fixnum))))
                              '((vector . (flonum fixnum))))
                 "Union of vector of flonum and vector of fixnum is vector of union")
    (assert-true (type-equal? (type-intersection '((vector . (flonum fixnum))) '((vector . (flonum))))
                              '((vector . (flonum))))
                 "Intersection of vector types")
    (assert-equal? (infer-types-expr (parse '(vector-ref v 0)) `((v . ,'((vector . (flonum))))))
                   type-flonum
                   "vector-ref of vector-flonum returns flonum")
    (assert-equal? (infer-types-expr (parse '(vector-ref v 0)) `((v . ,type-vector)))
                   type-top
                   "vector-ref of generic vector returns top")
    (assert-true (type-equal? (infer-types-expr (parse '(make-vector 10 1.5)) '())
                              '((vector . (flonum))))
                 "make-vector with 1.5 fill returns vector of flonum")
    (assert-true (type-equal? (infer-types-expr (parse '(vector 1 2.5)) '())
                              '((vector . (fixnum flonum))))
                 "vector with mixed literals returns vector of union")
    (let* ((input (parse '(let ((v (vector 1.5 2.5)))
                            (+ (vector-ref v 0) 1.5))))
           (output (simplify-ast input)))
      (assert-equal? (caddr output)
                     '(FlPlus (VectorRef (Var v) (Int 0)) (Flonum 1.5))
                     "Specializes addition of vector-ref to FlPlus when vector is flonums"))
    (let* ((input (parse '(let ((v (make-vector 10 0)))
                            (+ (vector-ref v 0) 1))))
           (output (simplify-ast input)))
      (assert-equal? (caddr output)
                     '(Plus (VectorRef (Var v) (Int 0)) (Int 1))
                     "Specializes addition of vector-ref to Plus when vector is fixnums")))

  (display "ALL TESTS PASSED SUCCESSFULLY!")
  (newline))

(run-tests)

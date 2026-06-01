(test-begin "multiple-values")

;; 1. values & call-with-values simple tests
(test-equal "single value returned normally" 42
    (call-with-values (lambda () (values 42))
      (lambda (x) x)))

(test-equal "zero values" 'zero
    (call-with-values (lambda () (values))
      (lambda () 'zero)))

(test-equal "two values" 5
    (call-with-values (lambda () (values 2 3))
      (lambda (x y) (+ x y))))

(test-equal "three values" 6
    (call-with-values (lambda () (values 1 2 3))
      (lambda (x y z) (* x (* y z)))))

;; 2. let-values bindings
(test-equal "let-values single variable list" 42
    (let-values (((x) (values 42)))
      x))

(test-equal "let-values two variables" 12
    (let-values (((x y) (values 5 7)))
      (+ x y)))

;; 3. let*-values bindings
(test-equal "let*-values sequential binding" 20
    (let*-values (((x y) (values 2 3))
                  ((z) (values (* x (+ y 2)))))
      (* z x)))

(test-end "multiple-values")

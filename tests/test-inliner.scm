(import (scheme base)
        (scheme write)
        (scheme cxr)
        (srfi 1)
        (gauche base)
        (simplify))

;; Basic test runner helper
(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

;; Helper to check if an AST contains an application of a specific variable
(define (contains-app-of? ast var-name)
  (cond
    ((not (pair? ast)) #f)
    ((and (eq? (car ast) 'App)
          (pair? (cadr ast))
          (eq? (car (cadr ast)) 'Var)
          (eq? (cadr (cadr ast)) var-name))
     #t)
    (else
     (any (lambda (x) (contains-app-of? x var-name))
          (filter pair? ast)))))

(define (any pred lst)
  (cond
    ((null? lst) #f)
    ((pred (car lst)) #t)
    (else (any pred (cdr lst)))))

;; -----------------------------------------------------------------------------
;; 1. Basic Inlining
;; -----------------------------------------------------------------------------
(let* ((input '(Program ((f (Void)))
                 (Begin
                   (SetVar f (Lambda (x) (App (Var +) ((Var x) (Int 1)))))
                   (App (Var f) ((Int 5))))))
       (result (simplify-ast input)))
  ;; 'f' is assigned via SetVar. It is inlinable.
  ;; After simplification, the call (App (Var f) ((Int 5))) should be inlined.
  ;; It should become (+ 5 1). Let's verify that 'f' is no longer called in the body.
  (test-equal? "Basic inlining: call is eliminated" #f (contains-app-of? (caddr result) 'f)))

;; -----------------------------------------------------------------------------
;; 2. Alpha Conversion / Variable Capture Prevention
;; -----------------------------------------------------------------------------
;; Let's define a global procedure 'f' that binds 'y' internally:
;; (define (f x) (let ((y 10)) (+ x y)))
;; And a caller that has its own 'y' = 42:
;; (let ((y 42)) (f y))
;;
;; If we inline 'f' without alpha-conversion, we get:
;; (let ((y 42)) (let ((y 10)) (+ y y))) -> (+ 10 10) = 20 (WRONG!)
;;
;; With alpha-conversion, the inner 'y' is renamed to a fresh gensym (e.g. g1):
;; (let ((y 42)) (let ((g1 10)) (+ y g1))) -> (+ 42 10) = 52 (CORRECT!)
(let* ((input '(Program ((f (Void)))
                 (Begin
                   (SetVar f (Lambda (x)
                               (Let ((y (Int 10)))
                                 (App (Var +) ((Var x) (Var y))))))
                   (Let ((y (Int 42)))
                     (App (Var f) ((Var y)))))))
       (result (simplify-ast input)))
  ;; Let's inspect the simplified body.
  ;; It should be inlined, and the bound variable 'y' from 'f' must be renamed.
  (let* ((body (caddr result)))
    (test-equal? "Alpha conversion: call to 'f' is inlined" #f (contains-app-of? body 'f))))

;; -----------------------------------------------------------------------------
;; 3. Size Budget Limits (SCHEME16_INLINE_LIMIT)
;; -----------------------------------------------------------------------------
;; Let's define a procedure 'large-proc' of size ~15 nodes.
;; (define (large-proc x) (+ (+ (+ x 1) 2) 3))
(let* ((input '(Program ((large-proc (Void)))
                 (Begin
                   (SetVar large-proc (Lambda (x)
                                         (App (Var +) (
                                           (App (Var +) (
                                             (App (Var +) ((Var x) (Int 1)))
                                             (Int 2)))
                                           (Int 3)))))
                   (App (Var large-proc) ((Int 5)))))))
  
  ;; A. With default limit (100), it should be inlined.
  (test-equal? "Size budget: inlined with default limit"
               #f
               (contains-app-of? (caddr (simplify-ast input)) 'large-proc))
  
  ;; B. With SCHEME16_INLINE_LIMIT=5, it should NOT be inlined (since size of (+ (+ (+ x 1) 2) 3) is > 5).
  (sys-setenv "SCHEME16_INLINE_LIMIT" "5" #t)
  (test-equal? "Size budget: NOT inlined when SCHEME16_INLINE_LIMIT=5"
               #t
               (contains-app-of? (caddr (simplify-ast input)) 'large-proc))
  
  ;; Reset environment variable
  (sys-unsetenv "SCHEME16_INLINE_LIMIT"))

;; -----------------------------------------------------------------------------
;; 4. Depth Limits (SCHEME16_INLINE_DEPTH_LIMIT)
;; -----------------------------------------------------------------------------
;; Let's define nested procedures:
;; f1 -> f2 -> f3 -> f4
;; f1 is a simple leaf.
(let* ((input '(Program ((f1 (Void)) (f2 (Void)) (f3 (Void)) (f4 (Void)))
                 (Begin
                   (SetVar f1 (Lambda (x) (App (Var +) ((Var x) (Int 1)))))
                   (SetVar f2 (Lambda (x) (App (Var f1) ((Var x)))))
                   (SetVar f3 (Lambda (x) (App (Var f2) ((Var x)))))
                   (SetVar f4 (Lambda (x) (App (Var f3) ((Var x)))))
                   (App (Var f4) ((Int 10)))))))
  
  ;; A. With default depth limit (3), f4 calls f3, which inlines f2, which inlines f1.
  ;; So the call to f4 inlines all of them.
  (let* ((res (simplify-ast input))
         (main-expr (last (caddr res))))
    (test-equal? "Depth limit: default inlines f3" #f (contains-app-of? main-expr 'f3))
    (test-equal? "Depth limit: default inlines f2" #f (contains-app-of? main-expr 'f2))
    (test-equal? "Depth limit: default inlines f1" #f (contains-app-of? main-expr 'f1)))

  ;; B. With SCHEME16_INLINE_DEPTH_LIMIT=1, we should only inline f4 -> f3.
  ;; f3's body (which is a call to f2) will be inlined, but the call to f2 inside it will NOT be inlined.
  (sys-setenv "SCHEME16_INLINE_DEPTH_LIMIT" "1" #t)
  (let* ((res (simplify-ast input))
         (main-expr (last (caddr res))))
    (test-equal? "Depth limit: limit=1 keeps f4->f3 call" #t (contains-app-of? main-expr 'f3))
    (test-equal? "Depth limit: limit=1 eliminates f3->f2 call" #f (contains-app-of? main-expr 'f2)))
  
  ;; Reset environment variable
  (sys-unsetenv "SCHEME16_INLINE_DEPTH_LIMIT"))

;; -----------------------------------------------------------------------------
;; 5. Recursion Prevention
;; -----------------------------------------------------------------------------
;; A recursive procedure should never be inlined.
;; (define (rec x) (if (= x 0) 0 (rec (- x 1))))
(let* ((input '(Program ((rec (Void)))
                 (Begin
                   (SetVar rec (Lambda (x)
                                 (If (App (Var =) ((Var x) (Int 0)))
                                     (Int 0)
                                     (App (Var rec) ((App (Var -) ((Var x) (Int 1))))))))
                   (App (Var rec) ((Int 10))))))
       (result (simplify-ast input)))
  ;; Verify that the recursive call inside 'rec''s body is NOT inlined.
  (test-equal? "Recursion protection: call is preserved, not inf-looped" #t (contains-app-of? (caddr result) 'rec)))

(display "All compiler inliner unit tests passed successfully!\n")

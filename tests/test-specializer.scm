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

;; Helper to recursively find a specific node tag in the AST
(define (find-node-tag ast tag)
  (cond
    ((not (pair? ast)) '())
    ((eq? (car ast) tag) (list ast))
    (else
     (append-map (lambda (child) (find-node-tag child tag))
                 (filter pair? ast)))))

;; Helper to find all application names in the AST
(define (find-all-called-funcs ast)
  (cond
    ((not (pair? ast)) '())
    ((and (eq? (car ast) 'App)
          (pair? (cadr ast))
          (eq? (car (cadr ast)) 'Var))
     (cons (cadr (cadr ast))
           (append-map find-all-called-funcs (caddr ast))))
    (else
     (append-map find-all-called-funcs (filter pair? ast)))))

;; -----------------------------------------------------------------------------
;; Test 1: Local Procedure Fixnum Specialization
;; -----------------------------------------------------------------------------
(let* ((input '(Program ()
                 (Letrec ((f (Lambda (x) (App (Var +) ((Var x) (Int 1))))))
                   (App (Var f) ((Int 10))))))
       (result (simplify-ast input))
       (letrec-nodes (find-node-tag result 'Letrec)))
  
  (test-equal? "Test 1: Letrec node is preserved" 1 (length letrec-nodes))
  (let* ((letrec-node (car letrec-nodes))
         (bindings (cadr letrec-node))
         (body (caddr letrec-node)))
    
    ;; There should be two bindings now: the original 'f' plus one specialized clone!
    (test-equal? "Test 1: Clone is generated and co-exists in Letrec" 2 (length bindings))
    (let* ((clone-binding (find (lambda (b) (not (eq? (car b) 'f))) bindings))
           (clone-body (caddr (cadr clone-binding))))
      
      (test-equal? "Test 1: Clone was successfully registered in Letrec" #t (pair? clone-binding))
      ;; The body of the clone should have (+ x 1) specialized to (Plus x 1)!
      (test-equal? "Test 1: Clone body is specialized to Plus" 'Plus (car clone-body))
      
      ;; Verify that the main body's call to 'f' was rewritten to call the clone!
      (let ((calls (find-all-called-funcs body)))
        (test-equal? "Test 1: Call site is rewritten to the clone" (car clone-binding) (car calls))))))

;; -----------------------------------------------------------------------------
;; Test 2: Local Procedure Flonum Specialization
;; -----------------------------------------------------------------------------
(let* ((input '(Program ()
                 (Letrec ((f (Lambda (x) (App (Var +) ((Var x) (Flonum 1.0))))))
                   (App (Var f) ((Flonum 3.14))))))
       (result (simplify-ast input))
       (letrec-nodes (find-node-tag result 'Letrec)))
  
  (test-equal? "Test 2: Letrec node is preserved" 1 (length letrec-nodes))
  (let* ((letrec-node (car letrec-nodes))
         (bindings (cadr letrec-node))
         (body (caddr letrec-node)))
    
    (test-equal? "Test 2: Clone is generated and co-exists in Letrec" 2 (length bindings))
    (let* ((clone-binding (find (lambda (b) (not (eq? (car b) 'f))) bindings))
           (clone-body (caddr (cadr clone-binding))))
      
      (test-equal? "Test 2: Clone was successfully registered in Letrec" #t (pair? clone-binding))
      ;; The body of the clone should have (+ x 1.0) specialized to (FlPlus x 1.0)!
      (test-equal? "Test 2: Clone body is specialized to FlPlus" 'FlPlus (car clone-body))
      
      (let ((calls (find-all-called-funcs body)))
        (test-equal? "Test 2: Call site is rewritten to the clone" (car clone-binding) (car calls))))))

;; -----------------------------------------------------------------------------
;; Test 3: Multiple Specializations (Fixnum and Flonum Co-existing)
;; -----------------------------------------------------------------------------
(let* ((input '(Program ()
                 (Letrec ((f (Lambda (x y) (App (Var +) ((Var x) (Var y))))))
                   (Let ((a (App (Var f) ((Int 10) (Int 20)))))
                     (App (Var f) ((Flonum 3.14) (Flonum 1.0)))))))
       (result (simplify-ast input))
       (letrec-nodes (find-node-tag result 'Letrec)))
  
  (test-equal? "Test 3: Letrec node is preserved" 1 (length letrec-nodes))
  (let* ((letrec-node (car letrec-nodes))
         (bindings (cadr letrec-node)))
    
    ;; We should have the original 'f' plus TWO specialized clones (one fixnum, one flonum)!
    (test-equal? "Test 3: Both clones are generated and co-exist in Letrec" 3 (length bindings))
    
    (let* ((clones (filter (lambda (b) (not (eq? (car b) 'f))) bindings))
           (clone1-body (caddr (cadr (car clones))))
           (clone2-body (caddr (cadr (cadr clones)))))
      
      ;; One clone must be Plus, and the other must be FlPlus!
      (let ((ops (sort (list (car clone1-body) (car clone2-body))
                       (lambda (a b) (string<? (symbol->string a) (symbol->string b))))))
        (test-equal? "Test 3: Specialized bodies contain both Plus and FlPlus" '(FlPlus Plus) ops)))))

(display "All compiler procedure specialization and cloning unit tests passed successfully!\n")

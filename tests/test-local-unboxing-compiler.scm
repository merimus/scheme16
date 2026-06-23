(import (scheme base)
        (scheme write)
        (type-inference)
        (parse)
        (simplify)
        (contify)
        (anf)
        (analysis)
        (closure)
        (codegen ast-lir)
        (codegen context))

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

;; Helper to run the full pipeline up to closure conversion
(define (compile-to-ast source)
  (closure-convert (analyze-ast (ast->anf (contify-ast (simplify-ast (parse source)))))))

(define (run-tests)
  (display "=== Running Local Type Unboxing Compiler Tests ===")
  (newline)

  ;; 1. Test unboxing of local variables in Let
  (let* ((ast (compile-to-ast '(let ((x 42) (y 100))
                                 (if x y 0))))
         (ctx (make-codegen-context (list '()) (list '()) (list 10 0) (list '()) (list 'g16_main) (lambda (x) 1) (list '()) (list '()) (list '()) (list '()) (list '()) (list '())))
         (lir (ast->lir ast '() -16 ctx)))
         
    (display "Generated LIR:\n")
    (for-each (lambda (insn) (write insn) (newline)) lir)
    (newline)

    ;; Verify that the LIR contains unbox-fixnum for the initializations of x and y
    (assert-true (member '(unbox-fixnum %rax %rax) lir)
                 "LIR contains unbox-fixnum coercion for initial values")

    ;; Verify that the LIR contains box-fixnum when the unboxed variables are read in generic context (like if condition or then branch)
    (assert-true (member '(box-fixnum %rax %rax) lir)
                 "LIR contains box-fixnum coercion for generic reads")
                 
    ;; Verify that the frame-size box has recorded 2 unboxed slots!
    (let ((frame-size-box (codegen-context-frame-size ctx)))
      (assert-equal? (cadr frame-size-box) 2 "Unboxed slots count is correctly recorded as 2"))
  )

  ;; 2. Test program with escaping variable
  (let* ((ast (compile-to-ast '(let ((x 42))
                                 (let ((y (lambda () x))) ;; x escapes because it is captured by lambda!
                                   y))))
         (ctx (make-codegen-context (list '()) (list '()) (list 10 0) (list '()) (list 'g16_main) (lambda (x) 1) (list '()) (list '()) (list '()) (list '()) (list '()) (list '())))
         (lir (begin
                (write (list 'analyzed-ast-2 ast)) (newline)
                (ast->lir ast '() -16 ctx))))
         
    ;; Since x escapes, it should NOT be unboxed!
    ;; Therefore, its initialization should NOT generate unbox-fixnum.
    ;; Let's check if the LIR has unbox-fixnum.
    (assert-true (not (member '(unbox-fixnum %rax %rax) lir))
                 "Escaping variable x is NOT unboxed (no unbox-fixnum generated)")
                 
    ;; Verify that the frame-size box has recorded 0 unboxed slots!
    (let ((frame-size-box (codegen-context-frame-size ctx)))
      (assert-equal? (cadr frame-size-box) 0 "Unboxed slots count is correctly recorded as 0 for escaping variables"))
  )

  (display "ALL TESTS PASSED SUCCESSFULLY!\n"))

(run-tests)

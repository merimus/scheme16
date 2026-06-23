(import (scheme base)
        (scheme write)
        (codegen lir)
        (codegen context))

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
  (display "=== Running LIR Unboxing Unit Tests ===")
  (newline)

  (let* ((ctx (make-codegen-context (list '()) (list '()) (list 0) (list '()) (list 'g16_main) (lambda (x) 1) (list '()) (list '()) (list '()) (list '()) (list '()) (list '()))))
    
    ;; 1. Test box-fixnum
    (assert-equal? (lir->assembly '((box-fixnum %rdi %rdi)) ctx)
                   '((salq (imm 3) %rdi))
                   "box-fixnum with same register")
                   
    (assert-equal? (lir->assembly '((box-fixnum %rdi %rax)) ctx)
                   '((movq %rdi %rax) (salq (imm 3) %rax))
                   "box-fixnum with different registers")

    ;; 2. Test unbox-fixnum
    (assert-equal? (lir->assembly '((unbox-fixnum %rdi %rdi)) ctx)
                   '((sarq (imm 3) %rdi))
                   "unbox-fixnum with same register")
                   
    (assert-equal? (lir->assembly '((unbox-fixnum %rdi %rax)) ctx)
                   '((movq %rdi %rax) (sarq (imm 3) %rax))
                   "unbox-fixnum with different registers")

    ;; 3. Test box-flonum
    (assert-equal? (lir->assembly '((box-flonum %xmm0 %rax g_label 3 5 0 12)) ctx)
                   '((movq (imm 12) %rdi)
                     (c-call-with-label "allocate_flonum" g_label 3 5 0))
                   "box-flonum with src=%xmm0 and dest=%rax")
                   
    (assert-equal? (lir->assembly '((box-flonum %xmm1 %rbx g_label 3 5 0 12)) ctx)
                   '((movsd %xmm1 %xmm0)
                     (movq (imm 12) %rdi)
                     (c-call-with-label "allocate_flonum" g_label 3 5 0)
                     (movq %rax %rbx))
                   "box-flonum with different registers")

    ;; 4. Test unbox-flonum
    (assert-equal? (lir->assembly '((unbox-flonum %rax %xmm0)) ctx)
                   '((movsd (offset -1 %rax) %xmm0))
                   "unbox-flonum from register")
                   
    (assert-equal? (lir->assembly '((unbox-flonum (offset -16 %rbp) %xmm1)) ctx)
                   '((movq (offset -16 %rbp) %r10)
                     (movsd (offset -1 %r10) %xmm1))
                   "unbox-flonum from stack offset (uses scratch register)")
  )
  (display "ALL TESTS PASSED SUCCESSFULLY!\n"))

(run-tests)

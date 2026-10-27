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

  (let* ((ctx (make-new-codegen-context 0 "")))
    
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
    (let ((res0 (lir->assembly '((box-flonum %xmm0 %rax g_label 3 5 0 12)) ctx)))
      (assert-equal? (car res0) '(movq %r15 %rax) "box-flonum starts with %r15 bump check")
      (assert-equal? (car (reverse res0)) '(addq (imm 16) %r15) "box-flonum ends with nursery bump")
      (assert-equal? (not (not (member '(movsd %xmm0 (offset 8 %r15)) res0))) #t "box-flonum stores flonum value")
      (assert-equal? (not (not (member '(movq (imm 824633720966) %rax) res0))) #t "box-flonum stores header with asid"))

    (let ((res1 (lir->assembly '((box-flonum %xmm1 %rbx g_label 3 5 0 12)) ctx)))
      (assert-equal? (car res1) '(movsd %xmm1 %xmm0) "box-flonum moves non-%xmm0 src to %xmm0")
      (assert-equal? (car (reverse res1)) '(movq %rax %rbx) "box-flonum moves %rax to non-%rax dest")
      (assert-equal? (not (not (member '(movsd %xmm0 (offset 8 %r15)) res1))) #t "box-flonum stores flonum value")
      (assert-equal? (not (not (member '(movq (imm 824633720966) %rax) res1))) #t "box-flonum stores header with asid"))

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

(import (scheme base)
        (scheme write)
        (scheme cxr)
        (codegen lir)
        (codegen context)
        (codegen stackmap))

(define (test-lir)
  (let* ((ctx (make-codegen-context
               (list '())        ;; lambdas
               (list '())        ;; stackmaps
               (list 6)          ;; frame-size
               (list '())        ;; closure-metadata
               (list #f)         ;; current-proc
               (lambda (x) 0)    ;; asid-generator
               (list '())        ;; strings-list
               (list '())        ;; flonums-list
               (list '())        ;; symbols-list
               (list '())        ;; allocation-sites
               ))
         (instructions
           '(
             (movq (imm 10) %rax)
             (safepoint L_ret_1 2 6 0)
             (c-call "some_c_func")
             (write-barrier %rax %rbx)
            )))
    (display "--- Testing LIR -> Assembly ---")
    (newline)
    (let ((assembly (lir->assembly instructions ctx)))
      (for-each (lambda (insn)
                  (write insn)
                  (newline))
                assembly)
      (newline)
      (display "--- Stackmaps Box ---")
      (newline)
      (let ((stackmaps (car (codegen-context-stackmaps ctx))))
        (write stackmaps)
        (newline)
        (let ((entry (car stackmaps)))
          (if (and (= (length stackmaps) 1)
                   (equal? (car entry) 'L_ret_1)
                   (= (cadr entry) 2)
                   (= (caddr entry) 6)
                   (= (cadddr entry) 0))
              (display "LIR Test: PASS\n")
              (display "LIR Test: FAIL\n")))))))

(test-lir)

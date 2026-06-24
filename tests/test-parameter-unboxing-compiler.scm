(import (scheme base)
        (scheme write)
        (scheme cxr)
        (type-inference)
        (parse)
        (simplify)
        (contify)
        (anf)
        (analysis)
        (closure)
        (codegen ast-lir)
        (codegen context)
        (srfi 1))

;; Simple host-independent string-contains helper
(define (my-string-contains str sub)
  (let ((len-str (string-length str))
        (len-sub (string-length sub)))
    (let loop ((i 0))
      (cond
        ((> (+ i len-sub) len-str) #f)
        ((string=? (substring str i (+ i len-sub)) sub) #t)
        (else (loop (+ i 1)))))))

(define (my-list-index pred lst)
  (let loop ((l lst) (idx 0))
    (cond
      ((null? l) #f)
      ((pred (car l)) idx)
      (else (loop (cdr l) (+ idx 1))))))

(define (my-sublist lst start end)
  (let loop ((l lst) (i 0) (acc '()))
    (cond
      ((null? l) (reverse acc))
      ((>= i end) (reverse acc))
      ((>= i start) (loop (cdr l) (+ i 1) (cons (car l) acc)))
      (else (loop (cdr l) (+ i 1) acc)))))

(define (assert-true val msg)
  (if (not val)
      (begin
        (display "FAIL: ")
        (display msg)
        (newline)
        (error "assertion failed" msg))
      #t))

;; Helper to run the full pipeline up to closure conversion
(define (compile-to-ast source)
  (closure-convert (analyze-ast (ast->anf (contify-ast (simplify-ast (parse source)))))))

(define (run-tests)
  (display "=== Running Interprocedural Parameter Unboxing Compiler Tests ===")
  (newline)

  ;; 1. Test unboxing of parameters in a non-tail-recursive local procedure (compiled as true Lambda)
  ;; Use specialized primitives (%bin=, %bin-, %bin+) to ensure perfect unboxed code generation.
  (let* ((ast (compile-to-ast '(Program ()
                                        (letrec ((f (lambda (x)
                                                      (if (%bin= x 0)
                                                          1
                                                          (%bin+ 1 (f (%bin- x 1)))))))
                                          (f 10)))))
         (ctx (make-codegen-context (list '()) (list '()) (list 10 0) (list '()) (list 'g16_main) (lambda (x) 1) (list '()) (list '()) (list '()) (list '()) (list '()) (list '())))
         (lir (ast->lir ast '() -16 ctx)))
         
    (display "Inferred Var Types:\n")
    (write (infer-and-collect-var-types ast))
    (newline)
    (newline)

    ;; Verify that the LIR contains the local lambda entry for f
    (let ((lambdas (car (codegen-context-lambdas ctx))))
      (assert-true (not (null? lambdas)) "At least one lambda was registered for emission")
      ;; Let's find the lambda for f (it will be one of the lambdas registered)
      (let loop-l ((ls lambdas))
        (if (null? ls)
            (error "Lambda for f not found")
            (let* ((lbl (caar ls))
                   (lambda-fn (cadr (car ls)))
                   (l-lir (lambda-fn)))
              ;; We check if it is f by checking if it spills parameter 'x'
              (if (any (lambda (insn) (and (pair? insn) (eq? (car insn) 'comment) (my-string-contains (cadr insn) "spill argument 'x"))) l-lir)
                  (begin
                    (display "Found Local Procedure f LIR:\n")
                    (for-each (lambda (insn) (write insn) (newline)) l-lir)
                    (newline)

                    ;; Verify that on procedure entry, the spilled parameter 'x' is read directly from %rdi without unboxing!
                    (let ((entry-spill-idx (my-list-index (lambda (insn) (and (pair? insn) (eq? (car insn) 'comment) (my-string-contains (cadr insn) "spill argument 'x"))) l-lir)))
                      (assert-true entry-spill-idx "Procedure entry has spill comment")
                      ;; The instruction immediately following the spill comment must be (movq %rdi (offset -16 %rbp))
                      (let ((spill-insn (list-ref l-lir (+ entry-spill-idx 1))))
                        (assert-true (and (pair? spill-insn) (eq? (car spill-insn) 'movq) (eq? (cadr spill-insn) '%rdi))
                                     "Procedure entry spills parameter directly from %rdi without unboxing!")))

                    ;; Verify that the recursive call (f (- x 1)) does NOT box the argument before calling f
                    (let ((call-idx (my-list-index (lambda (insn) (and (pair? insn) (eq? (car insn) 'comment) (my-string-contains (cadr insn) "direct call to f"))) l-lir)))
                      (assert-true call-idx "Body contains direct call comment")
                      ;; We check the instructions right before the call to ensure there is no box-fixnum on the argument being passed
                      ;; The argument is loaded into %rdi from the unboxed stack slot.
                      ;; Let's find the instruction loading %rdi before the call:
                      (let ((rdi-load-idx (let loop-i ((i (- call-idx 1)))
                                            (if (< i 0)
                                                #f
                                                (let ((insn (list-ref l-lir i)))
                                                  (if (and (pair? insn) (eq? (car insn) 'movq) (eq? (caddr insn) '%rdi))
                                                      i
                                                      (loop-i (- i 1))))))))
                        (assert-true rdi-load-idx "Found %rdi argument register setup before call")
                        ;; We check that there is NO box-fixnum instruction between the %rdi setup and the call!
                        (let ((has-box? (any (lambda (insn) (and (pair? insn) (eq? (car insn) 'box-fixnum)))
                                             (my-sublist l-lir rdi-load-idx call-idx))))
                          (assert-true (not has-box?) "No box-fixnum instruction is emitted between argument setup and call! (Argument passed 100% unboxed!)")))))

                  (loop-l (cdr ls)))))))

    (display "TEST 1 PASSED SUCCESSFULLY!\n")
  )

  (display "ALL TESTS PASSED SUCCESSFULLY!\n"))

(run-tests)

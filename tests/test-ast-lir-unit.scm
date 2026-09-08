(import (scheme base)
        (scheme write)
        (anf)
        (codegen ast-lir)
        (codegen context))

(define (test-ast-lir)
  (display "--- Testing AST -> LIR ---")
  (newline)
  (let* ((ctx (make-codegen-context
               (list '())        ;; lambdas
               (list '())        ;; stackmaps
               (list 6 0 0)      ;; frame-size
               (list '())        ;; closure-metadata
               (list #f)         ;; current-proc
               (lambda (x) 0)    ;; asid-generator
               (list '())        ;; strings-list
               (list '())        ;; flonums-list
               (list '())        ;; symbols-list
               (list '())        ;; globals-list
               (list '())        ;; static-closures-list
               (list '())        ;; allocation-sites
               (list #f)))       ;; parent-cell
         (ast1 '(Plus (Int 5) (Int 10)))
         (ast2 '(Let ((x (Int 42))) (Plus (Var x) (Int 1))))
         (ast3 '(If (Less (Int 5) (Int 10)) (Int 1) (Int 2)))
         (ast4 '(Car (Cons (Int 1) (Int 2))))
         (ast5 '(Let ((f (Lambda (x) (Plus (Var x) (Int 1)) () 6 #t))) (App (Var f) ((Int 10))))))
    (display "AST1: ") (write ast1) (newline)
     (let ((lir1 (ast->lir (ast->anf ast1) '() -16 ctx)))
       (for-each (lambda (insn) (write insn) (newline)) lir1))
     (newline)
     (display "AST2: ") (write ast2) (newline)
     (let ((lir2 (ast->lir (ast->anf ast2) '() -16 ctx)))
       (for-each (lambda (insn) (write insn) (newline)) lir2))
     (newline)
     (display "AST3: ") (write ast3) (newline)
     (let ((lir3 (ast->lir (ast->anf ast3) '() -16 ctx)))
       (for-each (lambda (insn) (write insn) (newline)) lir3))
     (newline)
     (display "AST4: ") (write ast4) (newline)
     (let ((lir4 (ast->lir (ast->anf ast4) '() -16 ctx)))
       (for-each (lambda (insn) (write insn) (newline)) lir4))
     (newline)
      (display "AST5: ") (write ast5) (newline)
      (let ((lir5 (ast->lir (ast->anf ast5) '() -16 ctx)))
        (for-each (lambda (insn) (write insn) (newline)) lir5))
    (newline)
    (display "--- Lambdas to Emit ---") (newline)
    (let ((lambdas (car (codegen-context-lambdas ctx))))
      (for-each (lambda (l)
                  (write (car l)) (newline)
                  (let ((thunk (cadr l)))
                    (let ((thunk-lir (thunk)))
                      (for-each (lambda (insn) (write insn) (newline)) thunk-lir)))
                  (newline))
                lambdas))
    (display "AST-LIR Test complete.\n")))

(test-ast-lir)

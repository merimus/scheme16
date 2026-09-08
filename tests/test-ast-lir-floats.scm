(import (scheme base)
        (scheme write)
        (codegen ast-lir)
        (codegen context))

(define (test-floats-lir)
  (display "--- Testing Floats/Strings AST -> LIR ---")
  (newline)
  (let* ((ctx (make-codegen-context
               (list '())        ;; lambdas
               (list '())        ;; stackmaps
               (list 6 0 0)      ;; frame-size
               (list '())        ;; closure-metadata
               (list #f)         ;; current-proc
               (lambda (x) 456)  ;; asid-generator
               (list '())        ;; strings-list
               (list '())        ;; flonums-list
               (list '())        ;; symbols-list
               (list '())        ;; globals-list
               (list '())        ;; static-closures-list
               (list '())        ;; allocation-sites
               (list #f)))       ;; parent-cell
         (ast-str '(LitStr "hello world"))
         (ast-fl '(Flonum 3.14159))
         (ast-add '(FlPlus (Var x) (Var y)))
         (ast-sub '(FlMinus (Var x) (Var y)))
         (ast-mul '(FlTimes (Var x) (Var y)))
         (ast-div '(FlDiv (Var x) (Var y)))
         (ast-eq '(FlEqual (Var x) (Var y)))
         (ast-lt '(FlLess (Var x) (Var y)))
         (ast-gt '(FlGreater (Var x) (Var y)))
         (ast-lte '(FlLessEqual (Var x) (Var y)))
         (ast-gte '(FlGreaterEqual (Var x) (Var y)))
         (ast-sin '(Sin (Var x)))
         (ast-atan2 '(Atan2 (Var x) (Var y)))
         (ast-nan '(NanP (Var x)))
         (ast-flp '(FlonumP (Var x)))
         (ast-f2i '(FlonumToInteger (Var x)))
         (ast-i2f '(IntegerToFlonum (Var x))))

    (define (test-ast name ast)
      (display name) (display ": ") (write ast) (newline)
      (let ((lir (ast->lir ast '((x stack -16) (y stack -24)) -32 ctx)))
        (for-each (lambda (insn) (write insn) (newline)) lir)
        (newline)))

    (test-ast "LitStr" ast-str)
    (test-ast "Flonum" ast-fl)
    (test-ast "FlPlus" ast-add)
    (test-ast "FlMinus" ast-sub)
    (test-ast "FlTimes" ast-mul)
    (test-ast "FlDiv" ast-div)
    (test-ast "FlEqual" ast-eq)
    (test-ast "FlLess" ast-lt)
    (test-ast "FlGreater" ast-gt)
    (test-ast "FlLessEqual" ast-lte)
    (test-ast "FlGreaterEqual" ast-gte)
    (test-ast "Sin" ast-sin)
    (test-ast "Atan2" ast-atan2)
    (test-ast "NanP" ast-nan)
    (test-ast "FlonumP" ast-flp)
    (test-ast "FlonumToInteger" ast-f2i)
    (test-ast "IntegerToFlonum" ast-i2f)
    
    (display "Strings list: ") (write (car (codegen-context-strings-list ctx))) (newline)
    (display "Flonums list: ") (write (car (codegen-context-flonums-list ctx))) (newline)
    (display "Floats LIR Test complete.\n")))

(test-floats-lir)

(import (scheme base)
        (scheme write)
        (scheme16 primitives))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

(test-equal? "arity void" 0 (primitive-procedure-arity 'void))
(test-equal? "arity car" 1 (primitive-procedure-arity 'car))
(test-equal? "arity cons" 2 (primitive-procedure-arity 'cons))
(test-equal? "arity vector-set!" 3 (primitive-procedure-arity 'vector-set!))
(test-equal? "arity unknown" #f (primitive-procedure-arity 'non-prim))

(test-equal? "parse-primitive? let" #t (parse-primitive? 'let))
(test-equal? "parse-primitive? cons" #t (parse-primitive? 'cons))
(test-equal? "parse-primitive? unknown" #f (parse-primitive? 'non-prim))

(display "All primitives unit tests passed successfully!\n")

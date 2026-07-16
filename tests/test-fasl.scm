(import (scheme base)
        (scheme write)
        (scheme file)
        (scheme16 fasl))

(define test-ast
  '(Program
     ((foo (Var bar)))
     (If (App (Var foo) ((Int 42)))
         (Int 1)
         (Int 0))
     ()))

(define test-macro-env
  '((my-macro transformer-rules)))

(define test-exports
  '((foo . g16_lib_test_foo)))

(define fasl-path "build/test_output.fasl")

(when (file-exists? fasl-path)
  (delete-file fasl-path))

;; 1. Serialize payload to FASL file
(write-fasl '(test library) test-exports test-macro-env test-ast fasl-path)

;; 2. Deserialize payload from FASL file
(let ((payload (read-fasl fasl-path)))
  (let ((lib-name (fasl-payload-library-name payload))
        (exports (fasl-payload-exports payload))
        (macro-env (fasl-payload-macro-env payload))
        (ast (fasl-payload-ast payload)))
    (if (and (equal? lib-name '(test library))
             (equal? exports test-exports)
             (equal? macro-env test-macro-env)
             (equal? ast test-ast))
        (begin
          (display "PASS: test-fasl roundtrip serialization\n")
          (when (file-exists? fasl-path)
            (delete-file fasl-path)))
        (begin
          (display "FAIL: test-fasl roundtrip serialization mismatch\n")
          (display "Expected: ") (write (list '(test library) test-exports test-macro-env test-ast)) (newline)
          (display "Got: ") (write payload) (newline)
          (error "FASL roundtrip verification failed")))))

(import (scheme base)
        (scheme write)
        (scheme complex)
        (scheme file)
        (scheme cxr))

;; Helper to verify assertions
(define (assert-equal expected actual msg)
  (if (equal? expected actual)
      (begin
        (display "PASS: ") (display msg) (newline)
        (flush-output-port))
      (begin
        (display "FAIL: ") (display msg) (newline)
        (display "  Expected: ") (write expected) (newline)
        (display "  Got:      ") (write actual) (newline)
        (flush-output-port)
        (error 'assertion_failed msg))))

(define (test-gc-types)
  (display "1. Allocating diverse heap objects...") (newline)

  ;; TYPE_PAIR (0)
  (let* ((p1 (cons 'pair-car 'pair-cdr))
         ;; TYPE_STRING (2)
         (s1 (string-append "dynamic-" "string"))
         ;; TYPE_VECTOR (4)
         (v1 (make-vector 4 #f)))
    (vector-set! v1 0 p1)
    (vector-set! v1 1 s1)
    
    ;; TYPE_BYTEVECTOR (5)
    (let* ((bv1 (make-bytevector 6 220))
           ;; TYPE_FLONUM (6)
           (fl1 12345.0) ; 12345.0
           (fl2 2.71828)
           ;; TYPE_RATIONAL (8)
           (r1 (/ 5 7))
           ;; TYPE_COMPLEX (9)
           (c1 (make-rectangular fl2 fl1))
           (c2 (make-rectangular 10 20)))
      (bytevector-u8-set! bv1 3 99)
      (vector-set! v1 2 bv1)
      (vector-set! v1 3 c1)

      ;; TYPE_CLOSURE (1)
      (let* ((captured-var "secret-message")
             (closure-1 (lambda (suffix) (string-append captured-var suffix))))
        
        ;; TYPE_PORT (7)
        (let* ((port-out (open-output-file "build/gc_type_test.txt"))
               (unused-write (begin (write-char (integer->char 88) port-out) (close-port port-out))) ; 'X'
               (port-in (open-input-file "build/gc_type_test.txt")))
          
          ;; Store everything in a nested structure (p-nest) to verify traversal of complex graph
          (let ((p-nest (cons (cons v1 r1) (cons closure-1 port-in))))
            (display "p-nest before GC: ") (write p-nest) (newline)
            (flush-output-port)
            (display "2. Triggering Minor GC (promotion to Old Gen)...") (newline)
            (flush-output-port)
            (collect-garbage 'minor #t)
            (display "p-nest after GC: ") (write p-nest) (newline)
            (display "Minor GC complete. Verifying data integrity...") (newline)
            (flush-output-port)

            ;; Verify all structures are correct post-minor-GC
            (assert-equal 'pair-car (car (vector-ref (car (car p-nest)) 0)) "Car of pair inside vector")
            (assert-equal 'pair-cdr (cdr (vector-ref (car (car p-nest)) 0)) "Cdr of pair inside vector")
            (assert-equal "dynamic-string" (vector-ref (car (car p-nest)) 1) "String inside vector")
            (assert-equal 99 (bytevector-u8-ref (vector-ref (car (car p-nest)) 2) 3) "Bytevector u8 ref")
            (assert-equal 220 (bytevector-u8-ref (vector-ref (car (car p-nest)) 2) 0) "Bytevector u8 ref default")
            (assert-equal 5 (numerator (cdr (car p-nest))) "Rational numerator")
            (assert-equal 7 (denominator (cdr (car p-nest))) "Rational denominator")
            (assert-equal 2.71828 (real-part (vector-ref (car (car p-nest)) 3)) "Complex real part (flonum)")
            (assert-equal 12345.0 (imag-part (vector-ref (car (car p-nest)) 3)) "Complex imag part (flonum)")
            (assert-equal "secret-message-suffix" ((car (cdr p-nest)) "-suffix") "Closure execution")
            (assert-equal #\X (read-char (cdr (cdr p-nest))) "Port read char")

            (display "3. Triggering Major GC...") (newline)
            (collect-garbage 'major #t)
            (display "Major GC complete. Verifying data integrity...") (newline)

            ;; Verify post-major-GC
            (assert-equal 'pair-car (car (vector-ref (car (car p-nest)) 0)) "Post-major pair car")
            (assert-equal "dynamic-string" (vector-ref (car (car p-nest)) 1) "Post-major string")
            (assert-equal 99 (bytevector-u8-ref (vector-ref (car (car p-nest)) 2) 3) "Post-major bytevector")
            (assert-equal 5 (numerator (cdr (car p-nest))) "Post-major rational numerator")
            (assert-equal 2.71828 (real-part (vector-ref (car (car p-nest)) 3)) "Post-major complex real")
            (assert-equal "secret-message-suffix2" ((car (cdr p-nest)) "-suffix2") "Post-major closure execution")
            (assert-equal #t (eof-object? (read-char (cdr (cdr p-nest)))) "Post-major port EOF check")

            (close-port (cdr (cdr p-nest)))
            (delete-file "build/gc_type_test.txt")
            (display "Verification of basic heap types: SUCCESS") (newline)))))))

(define (test-gc-continuation)
  (display "4. Testing Continuation (TYPE_CONTINUATION) GC survival...") (newline)
  
  ;; Capture a continuation, do some GC cycles, and invoke it.
  (let ((k-box (make-vector 1 #f))
        (env-val "env-lexical-value"))
    (let ((res (call/cc (lambda (k)
                          (vector-set! k-box 0 k)
                          'first-run))))
      (if (eq? res 'first-run)
          (begin
            (display "  Captured continuation. Triggering GCs before invocation...") (newline)
            (collect-garbage 'minor #t)
            (collect-garbage 'major #t)
            ;; Invoke k
            ((vector-ref k-box 0) 'second-run))
          (begin
            (assert-equal 'second-run res "Continuation resumption value")
            (assert-equal "env-lexical-value" env-val "Lexical variable survival after continuation jump and GCs")
            (display "Verification of Continuation GC survival: SUCCESS") (newline))))))

(define (test-gc-exception-handler)
  (display "5. Testing Exception Handlers & GC interactions...") (newline)
  (let ((lexical-handler-var "handler-lexical-env"))
    (with-exception-handler
      (lambda (ex)
        (assert-equal 'my-exception ex "Raised exception matches")
        (assert-equal "handler-lexical-env" lexical-handler-var "Handler lexical environment matches")
        (display "Verification of Exception Handler GC survival: SUCCESS") (newline))
      (lambda ()
        (display "  Inside exception handler block. Triggering GC...") (newline)
        ;; Allocate some garbage and collect
        (let ((dummy (cons 1 2)))
          (collect-garbage 'minor #t)
          (collect-garbage 'major #t)
          (raise 'my-exception))))))

(test-gc-types)
(test-gc-continuation)
(test-gc-exception-handler)
(display "All GC Type tests completed successfully!") (newline)

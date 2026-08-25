(import (scheme base)
        (scheme write)
        (scheme read))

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

(define (test-bignum-io)
  (display "--- Starting Bignum I/O & String Conversion Tests ---") (newline)

  (let ((max-fx 1152921504606846975))

    ;; 1. number->string in base 10
    (let ((b (+ max-fx 100)))
      (assert-equal "1152921504606847075" (number->string b) "number->string base 10 positive bignum")
      (assert-equal "-1152921504606847075" (number->string (- 0 b)) "number->string base 10 negative bignum"))

    ;; 2. string->number in base 10
    (let ((b (string->number "123456789012345678901234567890")))
      (assert-equal #t (%bignum? b) "string->number creates bignum")
      (assert-equal "123456789012345678901234567890" (number->string b) "roundtrip base 10"))

    ;; 3. Radix 16 (hex) conversions
    (assert-equal "ff" (number->string 255 16) "number->string 255 in hex")
    (assert-equal 255 (string->number "ff" 16) "string->number ff in hex")
    (let ((b (+ max-fx 1))) ;; 2^60 = 16^15
      (assert-equal "1000000000000000" (number->string b 16) "2^60 in hex is 1 followed by 15 zeros")
      (assert-equal #t (= b (string->number "1000000000000000" 16)) "hex string->number for 2^60"))

    ;; 4. Radix 2 (binary) and 8 (octal)
    (assert-equal "1010" (number->string 10 2) "binary 10")
    (assert-equal 10 (string->number "1010" 2) "string->number binary 10")
    (assert-equal "17" (number->string 15 8) "octal 15")

    ;; 5. Bignum source code literal
    (let ((lit 1000000000000000000000000))
      (assert-equal #t (%bignum? lit) "bignum literal in source code is bignum")
      (assert-equal "1000000000000000000000000" (number->string lit) "bignum literal string value"))

    ;; 6. read and write via ports
    (let ((p (open-output-string)))
      (write (+ max-fx 500) p)
      (let ((str (get-output-string p)))
        (close-port p)
        (assert-equal "1152921504606847475" str "write bignum to port")))

    (let ((p (open-input-string "9999999999999999999999999")))
      (let ((val (read p)))
        (close-port p)
        (assert-equal "9999999999999999999999999" (number->string val) "read bignum from port"))))

  (display "--- All Bignum I/O & String Conversion Tests PASSED ---") (newline))

(test-bignum-io)

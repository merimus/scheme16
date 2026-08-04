(import (scheme base)
        (scheme read)
        (scheme write))

(define (assert-true cond msg)
  (if cond
      (begin (display "PASS: ") (display msg) (newline))
      (begin (display "FAIL: ") (display msg) (newline) (error "Test failed" msg))))

;; 1. Fixed argument count calls to standard variadic functions (read-char / write-char)
(let ((p (open-input-string "abc")))
  (assert-true (char=? (read-char p) #\a) "read-char with 1 arg (port)")
  (assert-true (char=? (read-char p) #\b) "read-char second character")
  (assert-true (char=? (read-char p) #\c) "read-char third character")
  (assert-true (eof-object? (read-char p)) "read-char eof")
  (close-port p))

(let ((out (open-output-string)))
  (write-char #\x out)
  (write-char #\y out)
  (write-char #\z out)
  (assert-true (string=? (get-output-string out) "xyz") "write-char with 2 args (char, port)")
  (close-port out))

;; 2. Custom lambda-rest procedures called with exact fixed arguments
(define (custom-var fixed . rest)
  (cons fixed rest))

(assert-true (= (car (custom-var 1)) 1) "custom-var 1 arg car")
(assert-true (= (car (cdr (custom-var 1 2))) 2) "custom-var 2 args cdr car")

;; 3. Non-escaping rest list usage (e.g., length calculation or element picking)
(define (non-escaping-sum x . rest)
  (if (null? rest)
      x
      (+ x (car rest))))

(assert-true (= (non-escaping-sum 10) 10) "non-escaping-sum 1 arg")
(assert-true (= (non-escaping-sum 10 20) 30) "non-escaping-sum 2 args")

(display "All rest-arg optimization unit tests PASSED!\n")

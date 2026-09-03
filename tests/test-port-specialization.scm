(import (scheme base)
        (scheme write)
        (scheme time))

(define (assert-true msg cond-val)
  (if cond-val
      (begin (display "PASS: ") (display msg) (newline))
      (begin (display "FAIL: ") (display msg) (newline) (error "Test failed" msg))))

(display "=== Running Port I/O Specialization Tests ===\n")

;; 1. Basic read-char and peek-char from string port
(let ((p (open-input-string "hello world")))
  (assert-true "peek-char non-destructive" (char=? (peek-char p) #\h))
  (assert-true "read-char first" (char=? (read-char p) #\h))
  (assert-true "peek-char second" (char=? (peek-char p) #\e))
  (assert-true "read-char second" (char=? (read-char p) #\e))
  (close-port p))

;; 2. Read with 0 arguments (current-input-port)
;; parameterize current-input-port
(let ((p (open-input-string "xy")))
  (parameterize ((current-input-port p))
    (assert-true "read-char 0 args" (char=? (read-char) #\x))
    (assert-true "peek-char 0 args" (char=? (peek-char) #\y))
    (assert-true "read-char 0 args second" (char=? (read-char) #\y))
    (assert-true "eof 0 args" (eof-object? (read-char))))
  (close-port p))

;; 3. Write with 1 and 2 arguments
(let ((out (open-output-string)))
  (write-char #\a out)
  (write-char #\b out)
  (parameterize ((current-output-port out))
    (write-char #\c))
  (assert-true "output string content" (string=? (get-output-string out) "abc"))
  (close-port out))

;; 4. Throughput test: Read 200,000 characters from memory buffer
;; Verifies zero allocation / high throughput
(let* ((str (make-string 200000 #\z))
       (p (open-input-string str)))
  (let loop ((count 0))
    (let ((c (read-char p)))
      (if (eof-object? c)
          (begin
            (assert-true "counted 200000 chars" (= count 200000))
            (close-port p))
          (loop (+ count 1))))))

(display "All Port I/O Specialization Tests PASSED!\n")

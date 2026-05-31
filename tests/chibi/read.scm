(test-begin "read")

(define temp-file "build/test_read_temp.txt")

(if (file-exists? temp-file)
    (delete-file temp-file)
    #t)

;; Write the S-expressions to a file character by character
(call-with-output-file temp-file
  (lambda (p)
    ;; write: 123
    (write-char 49 p) (write-char 50 p) (write-char 51 p)
    (write-char 10 p) ; newline

    ;; write: foo
    (write-char 102 p) (write-char 111 p) (write-char 111 p)
    (write-char 10 p) ; newline

    ;; write: #t
    (write-char 35 p) (write-char 116 p)
    (write-char 10 p) ; newline

    ;; write: (a . b)
    (write-char 40 p) (write-char 97 p) (write-char 32 p) (write-char 46 p) (write-char 32 p) (write-char 98 p) (write-char 41 p)
    (write-char 10 p) ; newline

    ;; write: "hello"
    (write-char 34 p) (write-char 104 p) (write-char 101 p) (write-char 108 p) (write-char 108 p) (write-char 111 p) (write-char 34 p)
    (write-char 10 p) ; newline

    ;; write: #(1 2)
    (write-char 35 p) (write-char 40 p) (write-char 49 p) (write-char 32 p) (write-char 50 p) (write-char 41 p)
    (write-char 10 p)))

(test-assert (file-exists? temp-file))

;; Read all S-expressions back using read-file
(define datums (read-file temp-file))

(test-equal 6 (length datums))
(test-equal 123 (car datums))
(test-equal 'foo (cadr datums))
(test-equal #t (caddr datums))
(test-equal '(a . b) (cadddr datums))
(test-equal "hello" (list-ref datums 4))
(let ((vec (list-ref datums 5)))
  (test-assert (vector? vec))
  (test-equal 2 (vector-length vec))
  (test-equal 1 (vector-ref vec 0))
  (test-equal 2 (vector-ref vec 1)))

(delete-file temp-file)

(test-end)

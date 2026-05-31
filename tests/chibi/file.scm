(test-begin "file")

(define temp-file "build/test_temp_file.txt")

;; Verify delete-file on existing or non-existing file safely
(if (file-exists? temp-file)
    (delete-file temp-file)
    #t)

(test-assert (not (file-exists? temp-file)))

;; Write to file using call-with-output-file
(call-with-output-file temp-file
  (lambda (p)
    (write-char 65 p) ; 'A'
    (write-char 66 p) ; 'B'
    (write-char 10 p))) ; newline

(test-assert (file-exists? temp-file))

;; Read from file using call-with-input-file
(test-equal '(65 . 66)
            (call-with-input-file temp-file
              (lambda (p)
                (let ((c1 (read-char p))
                      (c2 (read-char p)))
                  (cons c1 c2)))))

;; Delete file
(test-assert (delete-file temp-file))
(test-assert (not (file-exists? temp-file)))

(test-end)

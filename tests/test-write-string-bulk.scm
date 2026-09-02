(import (scheme base) (scheme file) (scheme write))

(let ((filename "/tmp/test-bulk-write.txt")
      (test-str "The quick brown fox jumps over the lazy dog. 1234567890\n"))
  (call-with-output-file filename
    (lambda (p)
      (let loop ((n 0))
        (if (< n 1000)
            (begin
              (write-string test-str p)
              (loop (+ n 1)))
            (void)))))
  (display "Written. Now reading back...\n")
  (let ((size (call-with-input-file filename
                (lambda (p)
                  (let loop ((count 0))
                    (let ((c (read-char p)))
                      (if (eof-object? c)
                          count
                          (loop (+ count 1)))))))))
    (display "Read count: ")
    (display size)
    (newline)
    (if (= size 56000)
        (display "PASS: write-string bulk copy\n")
        (display "FAIL: mismatch\n"))))

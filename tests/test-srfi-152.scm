(import (scheme base)
        (scheme write)
        (srfi 152))

(define (main)
  ;; 1. Prefix and Suffix predicates
  (if (and (string-prefix? "lib_" "lib_scheme_base_+")
           (not (string-prefix? "sys_" "lib_scheme_base_+"))
           (string-suffix? "_+" "lib_scheme_base_+"))
      (write-string "PASS: srfi-152 string-prefix? & string-suffix?\n")
      (error "FAIL: srfi-152 prefix/suffix"))

  ;; 2. String trimming
  (if (and (string=? (string-trim "  hello  ") "hello  ")
           (string=? (string-trim-right "  hello  ") "  hello")
           (string=? (string-trim-both "  hello  ") "hello"))
      (write-string "PASS: srfi-152 string-trim\n")
      (error "FAIL: srfi-152 trimming"))

  ;; 3. String split and join
  (let* ((parts (string-split "foo/bar/baz" "/"))
         (joined (string-join parts ":")))
    (if (and (equal? parts '("foo" "bar" "baz"))
             (string=? joined "foo:bar:baz"))
        (write-string "PASS: srfi-152 string-split & string-join\n")
        (error "FAIL: srfi-152 split/join")))

  ;; 4. String take, drop, contains
  (if (and (string=? (string-take "abcdef" 3) "abc")
           (string=? (string-drop "abcdef" 3) "def")
           (number? (string-contains "abcdef" "cd")))
      (write-string "PASS: srfi-152 take/drop/contains\n")
      (error "FAIL: srfi-152 take/drop/contains")))

(main)

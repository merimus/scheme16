(import (scheme base)
        (scheme write)
        (scheme process-context)
        (scheme cxr)
        (scheme16 library))


(define (assert-equal expected actual label)
  (if (equal? expected actual)
      (display (string-append "PASS: " (string-append label "\n")))
      (begin
        (display (string-append "FAIL: " (string-append label "\n")))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (exit 1))))

;; 1. Test string=?
(assert-equal #t (string=? "hello" "hello") "string=? identical")
(assert-equal #f (string=? "hello" "world") "string=? different")
(assert-equal #f (string=? "hello" "hell") "string=? prefix")

;; 2. Test directory-part
(assert-equal "dir1/dir2/" (directory-part "dir1/dir2/file.scm") "directory-part double slash")
(assert-equal "dir1/" (directory-part "dir1/file.scm") "directory-part single slash")
(assert-equal "" (directory-part "file.scm") "directory-part no slash")

;; 3. Test library-name->path
(assert-equal "foo/bar/baz" (library-name->path '(foo bar baz)) "library-name->path triple")
(assert-equal "foo" (library-name->path '(foo)) "library-name->path single")

;; 4. Test find-library-file
(assert-equal "src/scheme16/library.scm" (find-library-file '(scheme16 library) '("src")) "find-library-file source load path")
(assert-equal #f (find-library-file '(scheme16 non-existent) '("src" "non-existent")) "find-library-file non-existent")

;; 5. Test parse-library-definition
(let ((parsed (parse-library-definition
               '(define-library (foo bar)
                  (export a b)
                  (import (scheme base) (scheme write))
                  (include "helper.scm")
                  (begin
                    (define a 10)
                    (define b 20))))))
  (assert-equal '(foo bar) (car parsed) "parse-library-definition name")
  (assert-equal '(a b) (cadr parsed) "parse-library-definition exports")
  (assert-equal '((scheme base) (scheme write)) (caddr parsed) "parse-library-definition imports")
  (assert-equal '("helper.scm") (cadddr parsed) "parse-library-definition includes")
  (assert-equal '((define a 10) (define b 20)) (car (cddddr parsed)) "parse-library-definition begins"))

(display "All library parser and resolver unit tests passed!\n")

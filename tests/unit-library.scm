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

;; 6. Test topological-sort
(assert-equal '(C B A) (topological-sort '((A . (B C)) (B . (C)) (C . ()))) "topological-sort standard DAG")
(assert-equal '(B A D C) (topological-sort '((A . (B)) (B . ()) (C . (D)) (D . ()))) "topological-sort multi-component")

(let ((circular-detected #f))
  (guard (ex (else (set! circular-detected #t)))
    (topological-sort '((A . (B)) (B . (C)) (C . (A)))))
  (assert-equal #t circular-detected "topological-sort circular detection"))

;; 7. Test library-name->prefix
(assert-equal 'lib_foo_bar_ (library-name->prefix '(foo bar)) "library-name->prefix standard")

;; 8. Test find-defined-variables
(assert-equal '(a f b) (find-defined-variables '((define a 10) (define (f x) (+ x a)) (define b 20))) "find-defined-variables extraction")

;; 9. Test make-renaming-map
(assert-equal '((a . lib_foo_bar_a) (b . lib_foo_bar_b)) (make-renaming-map '(a b) 'lib_foo_bar_) "make-renaming-map construction")

;; 10. Test rename-expr with lexical shadowing
(let ((rmap '((a . lib_foo_bar_a)
              (f . lib_foo_bar_f))))
  ;; Top-level renames
  (assert-equal '(define lib_foo_bar_a 10) (rename-expr '(define a 10) rmap '()) "rename-expr top-level define")
  (assert-equal '(+ lib_foo_bar_a 5) (rename-expr '(+ a 5) rmap '()) "rename-expr top-level use")
  ;; Shadowing by lambda parameter
  (assert-equal '(lambda (a) (+ a 5)) (rename-expr '(lambda (a) (+ a 5)) rmap '()) "rename-expr shadowed by lambda")
  ;; Shadowing by let binding
  (assert-equal '(let ((a 1)) (+ a 5)) (rename-expr '(let ((a 1)) (+ a 5)) rmap '()) "rename-expr shadowed by let")
  ;; Shadowing by letrec binding
  (assert-equal '(letrec ((a (lambda () 5))) (a)) (rename-expr '(letrec ((a (lambda () 5))) (a)) rmap '()) "rename-expr shadowed by letrec")
  ;; Quote preservation
  (assert-equal '(quote a) (rename-expr '(quote a) rmap '()) "rename-expr quote preservation"))

;; 11. Test bundle-program
(let ((bundled (bundle-program "tests/scratch-lib/main.scm" '("tests"))))
  (assert-equal '((define (lib_scratch-lib_math_add x y) (+ x y))
                  (display (lib_scratch-lib_math_add 10 20)))
                bundled
                "bundle-program multi-file modular link"))

(display "All library parser and resolver unit tests passed!\n")

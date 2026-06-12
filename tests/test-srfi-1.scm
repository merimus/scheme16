(import (scheme base) (scheme write) (srfi 1) (srfi 64))

(test-begin "srfi-1-tests")

(test-equal "xcons" '(b . a) (xcons 'a 'b))
(test-equal "cons*" '(a b c . d) (cons* 'a 'b 'c 'd))
(test-equal "list-tabulate" '(0 2 4 6) (list-tabulate 4 (lambda (x) (* x 2))))
(test-equal "list-copy" '(1 2 3) (list-copy '(1 2 3)))

(test-assert "proper-list? yes" (proper-list? '(1 2 3)))
(test-assert "proper-list? empty" (proper-list? '()))
(test-assert "proper-list? no dotted" (not (proper-list? '(1 2 . 3))))

(test-equal "fold" 10 (fold + 0 '(1 2 3 4)))
(test-equal "fold-right" 10 (fold-right + 0 '(1 2 3 4)))
(test-equal "reduce" 10 (reduce + 0 '(1 2 3 4)))

(test-equal "filter" '(2 4) (filter even? '(1 2 3 4 5)))
(test-equal "partition" '((2 4) 1 3 5) (partition even? '(1 2 3 4 5)))
(test-equal "remove" '(1 3 5) (remove even? '(1 2 3 4 5)))

(test-equal "find" 3 (find odd? '(2 4 3 6 5)))
(test-equal "find-tail" '(3 6 5) (find-tail odd? '(2 4 3 6 5)))

(test-assert "any true" (any odd? '(2 4 3 6)))
(test-assert "any false" (not (any odd? '(2 4 6 8))))
(test-assert "every true" (every even? '(2 4 6 8)))
(test-assert "every false" (not (every even? '(2 4 5 8))))

(test-equal "take" '(1 2) (take '(1 2 3 4) 2))
(test-equal "drop" '(3 4) (drop '(1 2 3 4) 2))
(test-equal "take-right" '(3 4) (take-right '(1 2 3 4) 2))
(test-equal "drop-right" '(1 2) (drop-right '(1 2 3 4) 2))

(test-equal "last" 4 (last '(1 2 3 4)))
(test-equal "last-pair" '(4) (last-pair '(1 2 3 4)))

(test-equal "zip" '((1 a) (2 b) (3 c)) (zip '(1 2 3) '(a b c)))
(test-equal "unzip2" '((1 2 3) (a b c)) (unzip2 '((1 a) (2 b) (3 c))))
(test-equal "count" 3 (count odd? '(1 2 3 4 5)))

(test-end "srfi-1-tests")

(import (scheme base) (scheme write) (srfi 64))

(test-begin "srfi-64-self-test")

(test-equal "addition" 4 (+ 2 2))
(test-assert "truth" #t)
(test-eq "equality" 'a 'a)

(test-end "srfi-64-self-test")

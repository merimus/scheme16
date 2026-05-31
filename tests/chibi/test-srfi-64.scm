;; Test SRFI-64 Framework Port
(import (scheme base) (scheme write))

(include "../../src/scheme/srfi-64.scm")

(test-begin "SRFI-64 Port Test")

(test-assert "True is true" #t)
(test-equal "Addition check" 7 (+ 3 4))
(test-eq "Symbol equality" 'foo 'foo)

(test-end)

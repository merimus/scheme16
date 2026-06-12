(import (scheme base) (scheme write) (srfi 143) (srfi 64))

(test-begin "srfi-143-tests")

(test-assert "fixnum? 0" (fixnum? 0))
(test-assert "fixnum? greatest" (fixnum? fx-greatest))
(test-assert "fixnum? least" (fixnum? fx-least))

(test-assert "fx=?" (fx=? 5 5))
(test-assert "fx<?" (fx<? 3 5))
(test-assert "fx>?" (fx>? 5 3))
(test-assert "fx<=?" (fx<=? 5 5))
(test-assert "fx>=?" (fx>=? 5 5))

(test-assert "fxzero?" (fxzero? 0))
(test-assert "fxpositive?" (fxpositive? 5))
(test-assert "fxnegative?" (fxnegative? -5))
(test-assert "fxodd?" (fxodd? 3))
(test-assert "fxeven?" (fxeven? 4))

(test-equal "fxmax" 5 (fxmax 3 5))
(test-equal "fxmin" 3 (fxmin 3 5))

(test-equal "fx+" 8 (fx+ 3 5))
(test-equal "fx-" 2 (fx- 5 3))
(test-equal "fx*" 15 (fx* 3 5))

(test-equal "fxneg" -5 (fxneg 5))
(test-equal "fxabs" 5 (fxabs -5))
(test-equal "fxsquare" 25 (fxsquare 5))
(test-equal "fxsqrt" 3 (fxsqrt 10))

(test-equal "fxnot" -6 (fxnot 5))
(test-equal "fxand" 1 (fxand 3 5))
(test-equal "fxor" 7 (fxor 3 5))
(test-equal "fxxor" 6 (fxxor 3 5))

(test-equal "fxarithmetic-shift left" 8 (fxarithmetic-shift 1 3))
(test-equal "fxarithmetic-shift right" 2 (fxarithmetic-shift 16 -3))

(test-equal "fxarithmetic-shift-left" 8 (fxarithmetic-shift-left 1 3))
(test-equal "fxarithmetic-shift-right" 2 (fxarithmetic-shift-right 16 3))

(test-end "srfi-143-tests")

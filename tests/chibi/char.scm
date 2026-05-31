(test-begin "characters")

;; Character predicate and simple ASCII conversions
(test-assert (char? 65)) ; 'A'
(test-assert (char? 97)) ; 'a'
(test-assert (not (char? "A")))
(test-assert (not (char? 'A)))

(test-assert (char=? 65 65))
(test-assert (not (char=? 65 97)))
(test-assert (char<? 65 97))
(test-assert (char>? 97 65))

(test-assert (char-alphabetic? 65))
(test-assert (char-alphabetic? 97))
(test-assert (not (char-alphabetic? 48))) ; '0'

(test-assert (char-numeric? 48))
(test-assert (not (char-numeric? 65)))

(test-assert (char-whitespace? 32)) ; space
(test-assert (char-whitespace? 10)) ; newline

(test-assert (char-upper-case? 65))
(test-assert (not (char-upper-case? 97)))

(test-assert (char-lower-case? 97))
(test-assert (not (char-lower-case? 65)))

(test-equal 65 (char-upcase 97))
(test-equal 65 (char-upcase 65))
(test-equal 97 (char-downcase 65))
(test-equal 97 (char-downcase 97))

(test-assert (char-ci=? 65 97))
(test-assert (char-ci=? 65 65))
(test-assert (char-ci<? 65 98)) ; 'A' < 'b'
(test-assert (char-ci>? 98 65)) ; 'b' > 'A'

(test-end)

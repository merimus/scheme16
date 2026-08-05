(define-library (scheme char)
  (export
    char-alphabetic? char-numeric? char-whitespace?
    char-upper-case? char-lower-case? char-upcase char-downcase
    char-ci=? char-ci<? char-ci>? char-ci<=? char-ci>=?
    string-ci=? string-ci<? string-ci>? string-ci<=? string-ci>=?)
  (import (scheme base)))

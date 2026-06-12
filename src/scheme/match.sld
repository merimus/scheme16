(define-library (scheme match)
  (export match match-lambda match-lambda* match-let match-let* match-letrec)
  (import (scheme base))
  (include "match.scm"))

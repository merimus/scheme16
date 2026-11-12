(define-library (srfi 26)
  (export cut cute)
  (cond-expand
    (freestanding)
    (else (import (scheme base))))
  (include "26.scm"))

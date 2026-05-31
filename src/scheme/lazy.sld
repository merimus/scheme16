(define-library (scheme lazy)
  (export
    promise? make-promise force delay delay-force)
  (import (scheme base)))

(define-library (srfi 1)
  (export
    xcons cons* list-tabulate list-copy proper-list? circular-list? dotted-list? null-list?
    fold fold-right pair-fold pair-fold-right reduce reduce-right
    filter partition remove find find-tail any every
    take drop take-right drop-right split-at last last-pair
    zip unzip1 unzip2 unzip3 unzip4 unzip5 count append-map
  )
  (import (scheme base))
  (include "1.scm"))

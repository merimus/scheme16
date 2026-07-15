(define-library (srfi 152)
  (export string=? string<? string>? string<=? string>=?
          string-ci=? string-ci<? string-ci>? string-ci<=? string-ci>=?
          string-null? string-every string-any
          string-tabulate string-unfold string-unfold-right
          reverse-list->string
          string-take string-drop string-take-right string-drop-right
          string-pad string-pad-right
          string-trim string-trim-right string-trim-both
          string-replace
          string-prefix-length string-suffix-length
          string-prefix? string-suffix?
          string-index string-index-right string-skip string-skip-right
          string-contains string-contains-right
          string-take-while string-take-while-right
          string-drop-while string-drop-while-right
          string-break string-span
          string-concatenate string-concatenate-reverse
          string-join
          string-fold string-fold-right string-count
          string-filter string-remove
          string-replicate string-segment string-split)
  (import (scheme base)
          (scheme cxr)
          (scheme case-lambda))
  (include "152.scm"))

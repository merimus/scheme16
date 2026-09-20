(define-library (simplify)
  (export simplify-ast alpha-convert
          set-external-inline-env!
          set-precompiled-scheme-base!
          extract-interface-inline-defs)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (scheme file)
          (srfi 1)
          (srfi 69)
          (scheme16 compat)
          (scheme16 context)
          (scheme16 ast-utils)
          (scheme process-context)
          (type-inference))
  (include "pass/alpha-convert.scm")
  (include "pass/simplify-analysis.scm"))

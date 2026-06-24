(define-library (codegen context)
  (export make-codegen-context
          codegen-context?
          codegen-context-lambdas
          codegen-context-lambdas-set!
          codegen-context-stackmaps
          codegen-context-stackmaps-set!
          codegen-context-frame-size
          codegen-context-frame-size-set!
          codegen-context-closure-metadata
          codegen-context-closure-metadata-set!
          codegen-context-current-proc
          codegen-context-current-proc-set!
          codegen-context-asid-generator
          codegen-context-strings-list
          codegen-context-strings-list-set!
          codegen-context-flonums-list
          codegen-context-flonums-list-set!
          codegen-context-symbols-list
          codegen-context-symbols-list-set!
          codegen-context-globals-list
          codegen-context-globals-list-set!
          codegen-context-static-closures-list
          codegen-context-static-closures-list-set!
          codegen-context-allocation-sites
          codegen-context-allocation-sites-set!
          codegen-context-parent-cell
          codegen-context-parent-cell-set!)
  (import (scheme base))
  (begin
    (define-record-type CodegenContext
      (make-codegen-context lambdas stackmaps frame-size closure-metadata current-proc asid-generator strings-list flonums-list symbols-list globals-list static-closures-list allocation-sites parent-cell)
      codegen-context?
      (lambdas codegen-context-lambdas codegen-context-lambdas-set!)
      (stackmaps codegen-context-stackmaps codegen-context-stackmaps-set!)
      (frame-size codegen-context-frame-size codegen-context-frame-size-set!)
      (closure-metadata codegen-context-closure-metadata codegen-context-closure-metadata-set!)
      (current-proc codegen-context-current-proc codegen-context-current-proc-set!)
      (asid-generator codegen-context-asid-generator)
      (strings-list codegen-context-strings-list codegen-context-strings-list-set!)
      (flonums-list codegen-context-flonums-list codegen-context-flonums-list-set!)
      (symbols-list codegen-context-symbols-list codegen-context-symbols-list-set!)
      (globals-list codegen-context-globals-list codegen-context-globals-list-set!)
      (static-closures-list codegen-context-static-closures-list codegen-context-static-closures-list-set!)
      (allocation-sites codegen-context-allocation-sites codegen-context-allocation-sites-set!)
      (parent-cell codegen-context-parent-cell codegen-context-parent-cell-set!))))

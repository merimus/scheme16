;;; Per-Compilation Context Record (<compiler-context>)
;;; Encapsulates all mutable state across macro expansion, source location tracking,
;;; type inference, simplification, and escape/free-variable analysis (C1).

(define-library (scheme16 context)
  (export make-compiler-context
          compiler-context?
          current-compiler-context
          default-compiler-context-box
          with-compiler-context
          reset-compiler-context!
          compiler-context-macro-env
          set-compiler-context-macro-env!
          compiler-context-hygiene-counter
          set-compiler-context-hygiene-counter!
          compiler-context-hygiene-table
          set-compiler-context-hygiene-table!
          compiler-context-source-locations
          set-compiler-context-source-locations!
          compiler-context-inferred-types
          set-compiler-context-inferred-types!
          compiler-context-param-escapes
          set-compiler-context-param-escapes!
          compiler-context-proc-params
          set-compiler-context-proc-params!
          compiler-context-free-vars-cache
          set-compiler-context-free-vars-cache!
          compiler-context-local-procs
          set-compiler-context-local-procs!
          compiler-context-solved-parameter-types
          set-compiler-context-solved-parameter-types!
          compiler-context-ref-counts
          set-compiler-context-ref-counts!
          compiler-context-call-sites
          set-compiler-context-call-sites!
          compiler-context-declarations
          set-compiler-context-declarations!
          compiler-context-warnings
          set-compiler-context-warnings!
          declare-proc!
          proc-has-declaration?
          get-proc-declarations
          export-proc-c-symbol!
          get-proc-c-export
          record-raw-fn-export!
          get-raw-fn-export
          record-c-export-wrapper!
          get-c-export-wrapper
          get-all-c-export-wrappers
          record-compiler-warning!
          compiler-context-freestanding?
          set-compiler-context-freestanding?!
          compiler-context-no-simd?
          set-compiler-context-no-simd?!
          compiler-context-extra-features
          set-compiler-context-extra-features!
          add-compiler-feature!
          compiler-feature-enabled?)
  (import (scheme base)
          (srfi 69))
  (begin
    (define-record-type <compiler-context>
      (%make-compiler-context
        macro-env
        hygiene-counter
        hygiene-table
        source-locations
        inferred-types
        param-escapes
        proc-params
        free-vars-cache
        local-procs
        solved-parameter-types
        ref-counts
        call-sites
        declarations
        warnings
        freestanding?
        no-simd?
        extra-features)
      compiler-context?
      (macro-env compiler-context-macro-env set-compiler-context-macro-env!)
      (hygiene-counter compiler-context-hygiene-counter set-compiler-context-hygiene-counter!)
      (hygiene-table compiler-context-hygiene-table set-compiler-context-hygiene-table!)
      (source-locations compiler-context-source-locations set-compiler-context-source-locations!)
      (inferred-types compiler-context-inferred-types set-compiler-context-inferred-types!)
      (param-escapes compiler-context-param-escapes set-compiler-context-param-escapes!)
      (proc-params compiler-context-proc-params set-compiler-context-proc-params!)
      (free-vars-cache compiler-context-free-vars-cache set-compiler-context-free-vars-cache!)
      (local-procs compiler-context-local-procs set-compiler-context-local-procs!)
      (solved-parameter-types compiler-context-solved-parameter-types set-compiler-context-solved-parameter-types!)
      (ref-counts compiler-context-ref-counts set-compiler-context-ref-counts!)
      (call-sites compiler-context-call-sites set-compiler-context-call-sites!)
      (declarations compiler-context-declarations set-compiler-context-declarations!)
      (warnings compiler-context-warnings set-compiler-context-warnings!)
      (freestanding? compiler-context-freestanding? set-compiler-context-freestanding?!)
      (no-simd? compiler-context-no-simd? set-compiler-context-no-simd?!)
      (extra-features compiler-context-extra-features set-compiler-context-extra-features!))

    (define (make-compiler-context)
      (%make-compiler-context
        '()
        0
        (make-hash-table eq?)
        (make-hash-table eq?)
        '()
        '()
        '()
        (make-hash-table eq?)
        '()
        '()
        '()
        '()
        (make-hash-table eq?)
        '()
        #f
        #f
        '()))

    (define (reset-compiler-context! ctx)
      (set-compiler-context-macro-env! ctx '())
      (set-compiler-context-hygiene-counter! ctx 0)
      (set-compiler-context-hygiene-table! ctx (make-hash-table eq?))
      (set-compiler-context-source-locations! ctx (make-hash-table eq?))
      (set-compiler-context-inferred-types! ctx '())
      (set-compiler-context-param-escapes! ctx '())
      (set-compiler-context-proc-params! ctx '())
      (set-compiler-context-free-vars-cache! ctx (make-hash-table eq?))
      (set-compiler-context-local-procs! ctx '())
      (set-compiler-context-solved-parameter-types! ctx '())
      (set-compiler-context-ref-counts! ctx '())
      (set-compiler-context-call-sites! ctx '())
      (set-compiler-context-declarations! ctx (make-hash-table eq?))
      (set-compiler-context-warnings! ctx '())
      (set-compiler-context-freestanding?! ctx #f)
      (set-compiler-context-no-simd?! ctx #f)
      (set-compiler-context-extra-features! ctx '())
      ctx)

    (define (add-compiler-feature! sym)
      (let* ((ctx (current-compiler-context))
             (s (if (string? sym) (string->symbol sym) sym))
             (curr (compiler-context-extra-features ctx)))
        (if (not (memq s curr))
            (set-compiler-context-extra-features! ctx (cons s curr)))))

    (define (compiler-feature-enabled? f)
      (let ((ctx (current-compiler-context)))
        (if (or (memq f (compiler-context-extra-features ctx))
                (if (compiler-context-freestanding? ctx)
                    (memq f '(scheme16 freestanding))
                    (memq f '(scheme16 host))))
            #t
            #f)))

    (define (declare-proc! name tag)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (curr (hash-table-ref/default tbl name '())))
        (if (not (memq tag curr))
            (hash-table-set! tbl name (cons tag curr)))))

    (define (proc-has-declaration? name tag)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (tags (hash-table-ref/default tbl name '())))
        (if (memq tag tags) #t #f)))

    (define (get-proc-declarations name)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx)))
        (hash-table-ref/default tbl name '())))

    (define (export-proc-c-symbol! name c-sym)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (curr (hash-table-ref/default tbl name '()))
             (str (if (symbol? c-sym) (symbol->string c-sym) c-sym)))
        (hash-table-set! tbl name (cons (list 'export-c-symbol str) curr))))

    (define (get-proc-c-export name)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (tags (hash-table-ref/default tbl name '())))
        (let loop ((ts tags))
          (cond
            ((null? ts) #f)
            ((and (pair? (car ts)) (pair? (cdar ts)) (eq? (caar ts) 'export-c-symbol))
             (cadr (car ts)))
            (else (loop (cdr ts)))))))

    (define (record-raw-fn-export! target-lbl orig-sym)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (curr (hash-table-ref/default tbl target-lbl '())))
        (hash-table-set! tbl target-lbl (cons (list 'raw-fn-export orig-sym) curr))))

    (define (get-raw-fn-export target-lbl)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (tags (hash-table-ref/default tbl target-lbl '())))
        (let loop ((ts tags))
          (cond
            ((null? ts) #f)
            ((and (pair? (car ts)) (pair? (cdar ts)) (eq? (caar ts) 'raw-fn-export))
             (cadr (car ts)))
            (else (loop (cdr ts)))))))

    (define (record-c-export-wrapper! impl-c-sym c-sym arg-types ret-type use-raw-buf? no-alloc? no-ffi-frame?)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (curr (hash-table-ref/default tbl '__c_export_wrappers__ '()))
             (impl-str (if (symbol? impl-c-sym) (symbol->string impl-c-sym) impl-c-sym))
             (c-str (if (symbol? c-sym) (symbol->string c-sym) c-sym))
             (entry (list impl-str c-str arg-types ret-type use-raw-buf? no-alloc? no-ffi-frame?)))
        (letrec ((replace-or-add
                   (lambda (lst)
                     (cond
                       ((null? lst) (list entry))
                       ((string=? (caar lst) impl-str) (cons entry (cdr lst)))
                       (else (cons (car lst) (replace-or-add (cdr lst))))))))
          (hash-table-set! tbl '__c_export_wrappers__ (replace-or-add curr)))))

    (define (get-c-export-wrapper impl-c-sym)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx))
             (lst (hash-table-ref/default tbl '__c_export_wrappers__ '()))
             (key (if (symbol? impl-c-sym) (symbol->string impl-c-sym) impl-c-sym)))
        (let loop ((xs lst))
          (cond
            ((null? xs) #f)
            ((string=? (caar xs) key) (car xs))
            (else (loop (cdr xs)))))))

    (define (get-all-c-export-wrappers)
      (let* ((ctx (current-compiler-context))
             (tbl (compiler-context-declarations ctx)))
        (hash-table-ref/default tbl '__c_export_wrappers__ '())))

    (define (record-compiler-warning! msg)
      (let ((ctx (current-compiler-context)))
        (set-compiler-context-warnings! ctx (cons msg (compiler-context-warnings ctx)))))

    (define default-compiler-context-box (cons (make-compiler-context) '()))

    (define (current-compiler-context)
      (car default-compiler-context-box))

    (define (with-compiler-context ctx thunk)
      (let ((prev (car default-compiler-context-box)))
        (set-car! default-compiler-context-box ctx)
        (let ((res (thunk)))
          (set-car! default-compiler-context-box prev)
          res)))
  ))

(define-library (scheme16 ast-utils)
  (export ast-atom?
          ast-leaf-tag?
          remove-duplicates
          lambda-free-vars
          scheme-symbol->abi-label
          raw-fn-abi-label

          ;; Lambda
          make-ast-lambda
          ast-lambda?
          ast-lambda-args
          ast-lambda-body
          ast-lambda-fvs
          ast-lambda-word-count
          ast-lambda-escaping?
          ast-lambda-debug-name
          ast-lambda-with-body
          ast-lambda-with-word-count

          ;; LambdaRest
          make-ast-lambda-rest
          ast-lambda-rest?
          ast-lambda-rest-fixed-args
          ast-lambda-rest-rest-arg
          ast-lambda-rest-body
          ast-lambda-rest-fvs
          ast-lambda-rest-word-count
          ast-lambda-rest-escaping?
          ast-lambda-rest-debug-name
          ast-lambda-rest-with-body
          ast-lambda-rest-with-word-count

          ;; JoinLabel & Jump
          make-ast-join-label
          ast-join-label?
          ast-join-label-name
          ast-join-label-params
          ast-join-label-body
          make-ast-jump
          ast-jump?
          ast-jump-target
          ast-jump-args

          ;; LambdaLabel
          make-ast-lambda-label
          ast-lambda-label?
          ast-lambda-label-name
          ast-lambda-label-env-var
          ast-lambda-label-args
          ast-lambda-label-body
          ast-lambda-label-word-count
          ast-lambda-label-debug-name
          ast-lambda-label-with-body-and-word-count

          ;; LambdaRestLabel
          make-ast-lambda-rest-label
          ast-lambda-rest-label?
          ast-lambda-rest-label-name
          ast-lambda-rest-label-env-var
          ast-lambda-rest-label-fixed-args
          ast-lambda-rest-label-rest-arg
          ast-lambda-rest-label-body
          ast-lambda-rest-label-word-count
          ast-lambda-rest-label-debug-name
          ast-lambda-rest-label-with-body-and-word-count

          ;; Core Nodes
          ast-node-tag
          assert-ast-tag!
          ast-binding-var
          ast-binding-val
          make-ast-program ast-program? ast-program-bindings ast-program-body ast-program-lifted
          make-ast-let ast-let? ast-let-bindings ast-let-body
          make-ast-letrec ast-letrec? ast-letrec-bindings ast-letrec-body ast-letrec-fvs
          make-ast-if ast-if? ast-if-test ast-if-consequent ast-if-alternate
          make-ast-setvar ast-setvar? ast-setvar-var ast-setvar-val
          make-ast-app ast-app? ast-app-proc ast-app-args
          make-ast-begin ast-begin? ast-begin-exprs
          make-ast-make-closure ast-make-closure? ast-make-closure-label ast-make-closure-env-args
          make-ast-closure-call ast-closure-call? ast-closure-call-proc ast-closure-call-args
          make-ast-var ast-var? ast-var-name
          make-ast-int ast-int? ast-int-val
          make-ast-bool ast-bool? ast-bool-val
          make-ast-flonum ast-flonum? ast-flonum-val
          make-ast-litstr ast-litstr? ast-litstr-val
          make-ast-litsym ast-litsym? ast-litsym-val
          make-ast-char ast-char? ast-char-val
          make-ast-null ast-null?
          make-ast-void ast-void?
          parse-location-string
          extract-dwarf-loc
          extract-dwarf-name
          count-setvars
          collect-mutated-vars
          collect-captured-vars
          collect-join-point-free-vars
          record-source-loc!
          lookup-source-loc
          source-locations-table
          set-current-read-filename!
          get-current-read-filename
          collect-parameter-escapes
          var-escapes-expr?)
  (import (scheme base)
          (scheme list)
          (scheme cxr)
          (scheme16 context)
          (srfi 1)
          (srfi 69))
  (cond-expand
    (gauche
     (import (only (gauche base) pair-attribute-get)))
    (else))
  (begin
    (define (source-locations-table)
      (compiler-context-source-locations (current-compiler-context)))

    (define (record-source-loc! obj loc-str)
      (if (pair? obj)
          (hash-table-set! (source-locations-table) obj loc-str))
      obj)

    (define (lookup-source-loc obj)
      (if (pair? obj)
          (let ((loc (hash-table-ref/default (source-locations-table) obj #f)))
            (if loc
                loc
                (cond-expand
                  (gauche
                   (let ((info (pair-attribute-get obj 'source-info #f)))
                     (if (pair? info)
                         (let ((fn (if (symbol? (car info))
                                       (symbol->string (car info))
                                       (if (string? (car info))
                                           (car info)
                                           "unknown")))
                               (line (if (pair? (cdr info))
                                         (cadr info)
                                         (cdr info))))
                           (string-append fn ":" (if (number? line) (number->string line) "0")))
                         #f)))
                  (else #f))))
          #f))

    (define current-read-filename-box (cons #f '()))
    (define (set-current-read-filename! fn)
      (set-car! current-read-filename-box fn))
    (define (get-current-read-filename)
      (car current-read-filename-box))

    (define (parse-location-string loc-str)
      (if (or (not (string? loc-str)) (string=? loc-str ""))
          (list "unknown" 0 0)
          (let loop ((chars (string->list loc-str)) (parts '()) (curr '()))
            (cond
              ((null? chars)
               (let ((all-parts (reverse (cons (list->string (reverse curr)) parts))))
                 (cond
                   ((>= (length all-parts) 3)
                    (list (car all-parts)
                          (or (string->number (cadr all-parts)) 0)
                          (or (string->number (caddr all-parts)) 0)))
                   ((= (length all-parts) 2)
                    (list (car all-parts)
                          (or (string->number (cadr all-parts)) 0)
                          0))
                   (else
                    (list (car all-parts) 0 0)))))
              ((eq? (car chars) #\:)
               (loop (cdr chars) (cons (list->string (reverse curr)) parts) '()))
              (else
               (loop (cdr chars) parts (cons (car chars) curr)))))))

    (define (extract-dwarf-loc dbg)
      (if (and (string? dbg) (> (string-length dbg) 0))
          (let ((len (string-length dbg)))
            (letrec ((find-char (lambda (str char start)
                                  (if (>= start len)
                                      #f
                                      (if (char=? (string-ref str start) char)
                                          start
                                          (find-char str char (+ start 1)))))))
              (let ((open-paren (find-char dbg #\( 0))
                    (close-paren (find-char dbg #\) 0)))
                (let ((loc-str (if (and open-paren close-paren (< open-paren close-paren))
                                   (substring dbg (+ open-paren 1) close-paren)
                                   (if (or (find-char dbg #\: 0)
                                           (find-char dbg #\/ 0)
                                           (find-char dbg #\. 0))
                                       dbg
                                       #f))))
                  (if loc-str
                      (let ((parsed (parse-location-string loc-str)))
                        (if (and (string? (car parsed)) (not (string=? (car parsed) "unknown")))
                            (list (car parsed)
                                  (max 1 (cadr parsed))
                                  (max 1 (caddr parsed)))
                            #f))
                      #f)))))
          #f))

    (define (extract-dwarf-name dbg)
      (if (and (string? dbg) (> (string-length dbg) 0))
          (let ((len (string-length dbg)))
            (letrec ((find-char (lambda (str char start)
                                  (if (>= start len)
                                      #f
                                      (if (char=? (string-ref str start) char)
                                          start
                                          (find-char str char (+ start 1)))))))
              (let ((open-paren (find-char dbg #\( 0)))
                (if open-paren
                    (let ((sub (substring dbg 0 open-paren)))
                      (let loop ((i (- (string-length sub) 1)))
                        (if (< i 0)
                            "lambda"
                            (if (char=? (string-ref sub i) #\space)
                                (loop (- i 1))
                                (substring sub 0 (+ i 1))))))
                    dbg))))
          "lambda"))

    (define ast-leaf-tags '(Int Flonum Char Bool LitStr LitSym Var Null Void))

    (define (ast-leaf-tag? tag)
      (if (memq tag ast-leaf-tags) #t #f))

    (define (ast-atom? expr)
      (and (pair? expr)
           (ast-leaf-tag? (car expr))))

    (define (remove-duplicates lst)
      (if (or (null? lst) (null? (cdr lst)))
          lst
          (let ((ht (make-hash-table eq?)))
            (let loop ((l lst) (acc '()))
              (if (null? l)
                  (reverse acc)
                  (let ((item (car l)))
                    (if (hash-table-ref/default ht item #f)
                        (loop (cdr l) acc)
                        (begin
                          (hash-table-set! ht item #t)
                          (loop (cdr l) (cons item acc))))))))))

    ;; --- Lambda Accessors & Constructors ---
    (define (make-ast-lambda args body . opts)
      (cond
        ((null? opts) (list 'Lambda args body))
        ((= (length opts) 1) (list 'Lambda args body (car opts)))
        ((= (length opts) 2) (list 'Lambda args body (car opts) (cadr opts)))
        ((= (length opts) 3) (list 'Lambda args body (car opts) (cadr opts) (caddr opts)))
        (else (list 'Lambda args body (car opts) (cadr opts) (caddr opts) (cadddr opts)))))

    (define (ast-lambda? node)
      (and (pair? node) (eq? (car node) 'Lambda)))

    (define (ast-lambda-args node) (cadr node))
    (define (ast-lambda-body node) (caddr node))
    (define (ast-lambda-fvs node) (if (> (length node) 3) (list-ref node 3) '()))
    (define (ast-lambda-word-count node) (if (> (length node) 4) (list-ref node 4) 0))
    (define (ast-lambda-escaping? node) (if (> (length node) 5) (list-ref node 5) #t))
    (define (ast-lambda-debug-name node) (if (> (length node) 6) (list-ref node 6) #f))

    (define (ast-lambda-with-body node new-body)
      (let ((len (length node)))
        (cond
          ((<= len 3) (make-ast-lambda (ast-lambda-args node) new-body))
          ((= len 4) (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node)))
          ((= len 5) (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node) (ast-lambda-word-count node)))
          ((= len 6) (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node) (ast-lambda-word-count node) (ast-lambda-escaping? node)))
          (else (make-ast-lambda (ast-lambda-args node) new-body (ast-lambda-fvs node) (ast-lambda-word-count node) (ast-lambda-escaping? node) (ast-lambda-debug-name node))))))

    (define (ast-lambda-with-word-count node new-word-count)
      (make-ast-lambda (ast-lambda-args node)
                        (ast-lambda-body node)
                        (ast-lambda-fvs node)
                        new-word-count
                        (ast-lambda-escaping? node)
                        (ast-lambda-debug-name node)))

    (define (lambda-free-vars expr)
      (if (ast-lambda? expr)
          (ast-lambda-fvs expr)
          (ast-lambda-rest-fvs expr)))

    ;; --- LambdaRest Accessors & Constructors ---
    (define (make-ast-lambda-rest fixed-args rest-arg body . opts)
      (cond
        ((null? opts) (list 'LambdaRest fixed-args rest-arg body))
        ((= (length opts) 1) (list 'LambdaRest fixed-args rest-arg body (car opts)))
        ((= (length opts) 2) (list 'LambdaRest fixed-args rest-arg body (car opts) (cadr opts)))
        ((= (length opts) 3) (list 'LambdaRest fixed-args rest-arg body (car opts) (cadr opts) (caddr opts)))
        (else (list 'LambdaRest fixed-args rest-arg body (car opts) (cadr opts) (caddr opts) (cadddr opts)))))

    (define (ast-lambda-rest? node)
      (and (pair? node) (eq? (car node) 'LambdaRest)))

    (define (ast-lambda-rest-fixed-args node) (cadr node))
    (define (ast-lambda-rest-rest-arg node) (caddr node))
    (define (ast-lambda-rest-body node) (cadddr node))
    (define (ast-lambda-rest-fvs node) (if (> (length node) 4) (list-ref node 4) '()))
    (define (ast-lambda-rest-word-count node) (if (> (length node) 5) (list-ref node 5) 0))
    (define (ast-lambda-rest-escaping? node) (if (> (length node) 6) (list-ref node 6) #t))
    (define (ast-lambda-rest-debug-name node) (if (> (length node) 7) (list-ref node 7) #f))

    (define (ast-lambda-rest-with-body node new-body)
      (let ((len (length node)))
        (cond
          ((<= len 4) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body))
          ((= len 5) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node)))
          ((= len 6) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node) (ast-lambda-rest-word-count node)))
          ((= len 7) (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node) (ast-lambda-rest-word-count node) (ast-lambda-rest-escaping? node)))
          (else (make-ast-lambda-rest (ast-lambda-rest-fixed-args node) (ast-lambda-rest-rest-arg node) new-body (ast-lambda-rest-fvs node) (ast-lambda-rest-word-count node) (ast-lambda-rest-escaping? node) (ast-lambda-rest-debug-name node))))))

    (define (ast-lambda-rest-with-word-count node new-word-count)
      (make-ast-lambda-rest (ast-lambda-rest-fixed-args node)
                            (ast-lambda-rest-rest-arg node)
                            (ast-lambda-rest-body node)
                            (ast-lambda-rest-fvs node)
                            new-word-count
                            (ast-lambda-rest-escaping? node)
                            (ast-lambda-rest-debug-name node)))

    ;; --- JoinLabel & Jump Accessors & Constructors ---
    (define (make-ast-join-label name params body)
      (list 'JoinLabel name params body))
    (define (ast-join-label? node)
      (and (pair? node) (eq? (car node) 'JoinLabel)))
    (define (ast-join-label-name node)
      (cadr (assert-ast-tag! node 'JoinLabel)))
    (define (ast-join-label-params node)
      (caddr (assert-ast-tag! node 'JoinLabel)))
    (define (ast-join-label-body node)
      (cadddr (assert-ast-tag! node 'JoinLabel)))

    (define (make-ast-jump target args)
      (list 'Jump target args))
    (define (ast-jump? node)
      (and (pair? node) (eq? (car node) 'Jump)))
    (define (ast-jump-target node)
      (cadr (assert-ast-tag! node 'Jump)))
    (define (ast-jump-args node)
      (caddr (assert-ast-tag! node 'Jump)))

    ;; --- LambdaLabel Accessors & Constructors ---
    (define (make-ast-lambda-label label env-var args body word-count . opts)
      (if (null? opts)
          (list 'LambdaLabel label env-var args body word-count)
          (list 'LambdaLabel label env-var args body word-count (car opts))))

    (define (ast-lambda-label? node)
      (and (pair? node) (eq? (car node) 'LambdaLabel)))

    (define (ast-lambda-label-name node) (cadr node))
    (define (ast-lambda-label-env-var node) (caddr node))
    (define (ast-lambda-label-args node) (cadddr node))
    (define (ast-lambda-label-body node) (list-ref node 4))
    (define (ast-lambda-label-word-count node) (list-ref node 5))
    (define (ast-lambda-label-debug-name node) (if (> (length node) 6) (list-ref node 6) #f))

    (define (ast-lambda-label-with-body-and-word-count node new-body new-word-count)
      (let ((dbg (ast-lambda-label-debug-name node)))
        (if dbg
            (make-ast-lambda-label (ast-lambda-label-name node)
                                  (ast-lambda-label-env-var node)
                                  (ast-lambda-label-args node)
                                  new-body
                                  new-word-count
                                  dbg)
            (make-ast-lambda-label (ast-lambda-label-name node)
                                  (ast-lambda-label-env-var node)
                                  (ast-lambda-label-args node)
                                  new-body
                                  new-word-count))))

    ;; --- LambdaRestLabel Accessors & Constructors ---
    (define (make-ast-lambda-rest-label label env-var fixed-args rest-arg body word-count . opts)
      (if (null? opts)
          (list 'LambdaRestLabel label env-var fixed-args rest-arg body word-count)
          (list 'LambdaRestLabel label env-var fixed-args rest-arg body word-count (car opts))))

    (define (ast-lambda-rest-label? node)
      (and (pair? node) (eq? (car node) 'LambdaRestLabel)))

    (define (ast-lambda-rest-label-name node) (cadr node))
    (define (ast-lambda-rest-label-env-var node) (caddr node))
    (define (ast-lambda-rest-label-fixed-args node) (cadddr node))
    (define (ast-lambda-rest-label-rest-arg node) (list-ref node 4))
    (define (ast-lambda-rest-label-body node) (list-ref node 5))
    (define (ast-lambda-rest-label-word-count node) (list-ref node 6))
    (define (ast-lambda-rest-label-debug-name node) (if (> (length node) 7) (list-ref node 7) #f))

    (define (ast-lambda-rest-label-with-body-and-word-count node new-body new-word-count)
      (let ((dbg (ast-lambda-rest-label-debug-name node)))
        (if dbg
            (make-ast-lambda-rest-label (ast-lambda-rest-label-name node)
                                       (ast-lambda-rest-label-env-var node)
                                       (ast-lambda-rest-label-fixed-args node)
                                       (ast-lambda-rest-label-rest-arg node)
                                       new-body
                                       new-word-count
                                       dbg)
            (make-ast-lambda-rest-label (ast-lambda-rest-label-name node)
                                       (ast-lambda-rest-label-env-var node)
                                       (ast-lambda-rest-label-fixed-args node)
                                       (ast-lambda-rest-label-rest-arg node)
                                       new-body
                                       new-word-count))))

    ;; --- Common Core Node Accessors ---
    (define (ast-node-tag node)
      (and (pair? node) (car node)))

    (define (assert-ast-tag! node expected-tag)
      (if (and (pair? node) (eq? (car node) expected-tag))
          node
          (error 'assert-ast-tag!_mismatch expected-tag (if (pair? node) (car node) node))))

    (define (ast-binding-var b) (car b))
    (define (ast-binding-val b) (cadr b))

    (define (make-ast-program bindings body . opt-lifted)
      (if (null? opt-lifted)
          (list 'Program bindings body)
          (list 'Program bindings body (car opt-lifted))))
    (define (ast-program? node) (and (pair? node) (eq? (car node) 'Program)))
    (define (ast-program-bindings node) (cadr (assert-ast-tag! node 'Program)))
    (define (ast-program-body node) (caddr (assert-ast-tag! node 'Program)))
    (define (ast-program-lifted node)
      (let ((n (assert-ast-tag! node 'Program)))
        (if (> (length n) 3) (cadddr n) '())))

    (define (make-ast-let bindings body) (list 'Let bindings body))
    (define (ast-let? node) (and (pair? node) (eq? (car node) 'Let)))
    (define (ast-let-bindings node) (cadr (assert-ast-tag! node 'Let)))
    (define (ast-let-body node) (caddr (assert-ast-tag! node 'Let)))

    (define (make-ast-letrec bindings body . opt-fvs)
      (if (null? opt-fvs)
          (list 'Letrec bindings body)
          (list 'Letrec bindings body (car opt-fvs))))
    (define (ast-letrec? node) (and (pair? node) (eq? (car node) 'Letrec)))
    (define (ast-letrec-bindings node) (cadr (assert-ast-tag! node 'Letrec)))
    (define (ast-letrec-body node) (caddr (assert-ast-tag! node 'Letrec)))
    (define (ast-letrec-fvs node)
      (let ((n (assert-ast-tag! node 'Letrec)))
        (if (> (length n) 3) (cadddr n) '())))

    (define (make-ast-if test consequent alternate) (list 'If test consequent alternate))
    (define (ast-if? node) (and (pair? node) (eq? (car node) 'If)))
    (define (ast-if-test node) (cadr (assert-ast-tag! node 'If)))
    (define (ast-if-consequent node) (caddr (assert-ast-tag! node 'If)))
    (define (ast-if-alternate node) (cadddr (assert-ast-tag! node 'If)))

    (define (make-ast-setvar var val) (list 'SetVar var val))
    (define (ast-setvar? node) (and (pair? node) (eq? (car node) 'SetVar)))
    (define (ast-setvar-var node) (cadr (assert-ast-tag! node 'SetVar)))
    (define (ast-setvar-val node) (caddr (assert-ast-tag! node 'SetVar)))

    (define (make-ast-app proc args) (list 'App proc args))
    (define (ast-app? node) (and (pair? node) (eq? (car node) 'App)))
    (define (ast-app-proc node) (cadr (assert-ast-tag! node 'App)))
    (define (ast-app-args node) (caddr (assert-ast-tag! node 'App)))

    (define (make-ast-begin exprs) (list 'Begin exprs))
    (define (ast-begin? node) (and (pair? node) (eq? (car node) 'Begin)))
    (define (ast-begin-exprs node) (cadr (assert-ast-tag! node 'Begin)))

    (define (make-ast-make-closure label env-args) (list 'MakeClosure label env-args))
    (define (ast-make-closure? node) (and (pair? node) (eq? (car node) 'MakeClosure)))
    (define (ast-make-closure-label node) (cadr (assert-ast-tag! node 'MakeClosure)))
    (define (ast-make-closure-env-args node) (caddr (assert-ast-tag! node 'MakeClosure)))

    (define (make-ast-closure-call proc args) (list 'ClosureCall proc args))
    (define (ast-closure-call? node) (and (pair? node) (eq? (car node) 'ClosureCall)))
    (define (ast-closure-call-proc node) (cadr (assert-ast-tag! node 'ClosureCall)))
    (define (ast-closure-call-args node) (caddr (assert-ast-tag! node 'ClosureCall)))

    (define (make-ast-var name) (list 'Var name))
    (define (ast-var? node) (and (pair? node) (eq? (car node) 'Var)))
    (define (ast-var-name node) (cadr (assert-ast-tag! node 'Var)))

    (define (make-ast-int val) (list 'Int val))
    (define (ast-int? node) (and (pair? node) (eq? (car node) 'Int)))
    (define (ast-int-val node) (cadr (assert-ast-tag! node 'Int)))

    (define (make-ast-bool val) (list 'Bool val))
    (define (ast-bool? node) (and (pair? node) (eq? (car node) 'Bool)))
    (define (ast-bool-val node) (cadr (assert-ast-tag! node 'Bool)))

    (define (make-ast-flonum val) (list 'Flonum val))
    (define (ast-flonum? node) (and (pair? node) (eq? (car node) 'Flonum)))
    (define (ast-flonum-val node) (cadr (assert-ast-tag! node 'Flonum)))

    (define (make-ast-litstr val) (list 'LitStr val))
    (define (ast-litstr? node) (and (pair? node) (eq? (car node) 'LitStr)))
    (define (ast-litstr-val node) (cadr (assert-ast-tag! node 'LitStr)))

    (define (make-ast-litsym val) (list 'LitSym val))
    (define (ast-litsym? node) (and (pair? node) (eq? (car node) 'LitSym)))
    (define (ast-litsym-val node) (cadr (assert-ast-tag! node 'LitSym)))

    (define (make-ast-char val) (list 'Char val))
    (define (ast-char? node) (and (pair? node) (eq? (car node) 'Char)))
    (define (ast-char-val node) (cadr (assert-ast-tag! node 'Char)))

    (define (make-ast-null) (list 'Null))
    (define (ast-null? node) (and (pair? node) (eq? (car node) 'Null)))

    (define (make-ast-void) (list 'Void))
    (define (ast-void? node) (and (pair? node) (eq? (car node) 'Void)))

    ;; --- Mutated & SetVar Analysis ---
    (define (count-setvars ast)
      (let ((counts-ht (make-hash-table eq?)))
        (letrec ((add-count! (lambda (var)
                               (hash-table-set! counts-ht var
                                                (+ 1 (hash-table-ref/default counts-ht var 0)))))
                 (rec (lambda (node)
                        (cond
                          ((not (pair? node)) #f)
                          (else
                           (let ((tag (car node)))
                             (cond
                               ((or (eq? tag 'Lit) (eq? tag 'Quote) (eq? tag 'LitSym) (eq? tag 'LitStr)) #f)
                               ((eq? tag 'SetVar)
                                (add-count! (cadr node))
                                (rec (caddr node)))
                               ((eq? tag 'Let)
                                (for-each (lambda (b) (rec (cadr b))) (cadr node))
                                (rec (caddr node)))
                               ((eq? tag 'Letrec)
                                (for-each (lambda (b) (rec (cadr b))) (cadr node))
                                (rec (caddr node)))
                               ((eq? tag 'Lambda)
                                (rec (caddr node)))
                               ((eq? tag 'LambdaRest)
                                (rec (cadddr node)))
                               ((eq? tag 'App)
                                (rec (cadr node))
                                (for-each rec (caddr node)))
                               (else
                                (rec (car node))
                                (rec (cdr node))))))))))
          (rec ast)
          (hash-table->alist counts-ht))))

    (define (collect-mutated-vars ast . opt-globals)
      (let* ((globals (if (null? opt-globals) '() (car opt-globals)))
             (init-globals (if (and (pair? ast) (eq? (car ast) 'Program))
                               (filter (lambda (b)
                                         (and (pair? (cadr b))
                                              (not (eq? (car (cadr b)) 'Void))))
                                       (cadr ast))
                               '()))
             (init-global-names (map car init-globals))
             (counts (count-setvars ast)))
        (let loop ((entries counts) (mutated '()))
          (if (null? entries)
              mutated
              (let* ((entry (car entries))
                     (var (car entry))
                     (count (cdr entry))
                     (is-global? (memq var globals))
                     (has-init? (memq var init-global-names)))
                (if (or (and is-global? (if has-init? (> count 0) (> count 1)))
                        (and (not is-global?) (> count 0)))
                    (loop (cdr entries) (cons var mutated))
                    (loop (cdr entries) mutated)))))))

    ;; --- Free Variable Capture Analysis ---
    (define (collect-captured-vars ast)
      (let ((captured '()))
        (define (rec node)
          (cond
            ((not (pair? node)) #f)
            ((symbol? (car node))
             (let ((tag (car node)))
               (cond
                 ((memq tag '(Lambda LambdaRest))
                  (set! captured (append (lambda-free-vars node) captured))
                  (rec (caddr node)))
                 ((eq? tag 'MakeClosure)
                  (let ((fv-syms (map cadr (caddr node))))
                    (set! captured (append fv-syms captured))))
                 ((eq? tag 'Program)
                  (for-each (lambda (b) (rec (cadr b))) (cadr node))
                  (rec (caddr node))
                  (for-each rec (cadddr node)))
                 ((eq? tag 'LambdaLabel)
                  (rec (ast-lambda-label-body node)))
                 ((eq? tag 'LambdaRestLabel)
                  (rec (ast-lambda-rest-label-body node)))
                 (else
                  (for-each rec (cdr node))))))
            (else
             (rec (car node))
             (rec (cdr node)))))
        (rec ast)
        (remove-duplicates captured)))

    ;; --- Free Variable Analysis for JoinPoints ---
    (define (ast-free-vars node bound)
      (cond
        ((not (pair? node)) '())
        ((not (symbol? (car node)))
         (append (ast-free-vars (car node) bound)
                 (ast-free-vars (cdr node) bound)))
        (else
         (let ((tag (car node)))
           (cond
             ((memq tag '(Int Flonum Char Bool LitStr LitSym Null Void Quote Lit))
              '())
             ((eq? tag 'Var)
              (let ((sym (cadr node)))
                (if (memq sym bound) '() (list sym))))
             ((eq? tag 'SetVar)
              (let ((sym (cadr node))
                    (val (caddr node)))
                (append (if (memq sym bound) '() (list sym))
                        (ast-free-vars val bound))))
             ((eq? tag 'Let)
              (let ((bindings (cadr node))
                    (body (caddr node)))
                (let ((bindings-free (append-map (lambda (b) (ast-free-vars (cadr b) bound)) bindings))
                      (new-bound (append (map car bindings) bound)))
                  (append bindings-free (ast-free-vars body new-bound)))))
             ((eq? tag 'Letrec)
              (let ((bindings (cadr node))
                    (body (caddr node)))
                (let* ((new-bound (append (map car bindings) bound))
                       (bindings-free (append-map (lambda (b) (ast-free-vars (cadr b) new-bound)) bindings)))
                  (append bindings-free (ast-free-vars body new-bound)))))
             ((eq? tag 'JoinLabel)
              (let ((params (caddr node))
                    (body (cadddr node)))
                (ast-free-vars body (append params bound))))
             ((eq? tag 'Jump)
              (let ((target (cadr node))
                    (args (caddr node)))
                (append (ast-free-vars target bound)
                        (append-map (lambda (a) (ast-free-vars a bound)) args))))
             ((eq? tag 'Lambda)
              (let ((args (cadr node))
                    (body (caddr node)))
                (ast-free-vars body (append args bound))))
             ((eq? tag 'LambdaRest)
              (let ((fixed-args (cadr node))
                    (rest-arg (caddr node))
                    (body (cadddr node)))
                (ast-free-vars body (append (cons rest-arg fixed-args) bound))))
             ((eq? tag 'LambdaLabel)
              (let ((env-var (ast-lambda-label-env-var node))
                    (args (ast-lambda-label-args node))
                    (body (ast-lambda-label-body node)))
                (ast-free-vars body (cons env-var (append args bound)))))
             ((eq? tag 'LambdaRestLabel)
              (let ((env-var (ast-lambda-rest-label-env-var node))
                    (fixed-args (ast-lambda-rest-label-fixed-args node))
                    (rest-arg (ast-lambda-rest-label-rest-arg node))
                    (body (ast-lambda-rest-label-body node)))
                (ast-free-vars body (cons env-var (cons rest-arg (append fixed-args bound))))))
             ((eq? tag 'MakeClosure)
              (let ((fvs (caddr node)))
                (append-map (lambda (fv) (ast-free-vars fv bound)) fvs)))
             ((eq? tag 'ClosureRef)
              (ast-free-vars (cadr node) bound))
             ((eq? tag 'ClosureCall)
              (let ((proc (cadr node))
                    (args (caddr node)))
                (append (ast-free-vars proc bound)
                        (append-map (lambda (a) (ast-free-vars a bound)) args))))
             ((eq? tag 'Program)
              (let ((globals (cadr node))
                    (body (caddr node))
                    (lambdas (if (> (length node) 3) (cadddr node) '())))
                (append (append-map (lambda (b) (ast-free-vars (cadr b) bound)) globals)
                        (ast-free-vars body bound)
                        (append-map (lambda (l) (ast-free-vars l bound)) lambdas))))
             ((eq? tag 'Begin)
              (append-map (lambda (e) (ast-free-vars e bound)) (cadr node)))
             ((eq? tag 'App)
              (let ((proc (cadr node))
                    (args (caddr node)))
                (append (ast-free-vars proc bound)
                        (append-map (lambda (a) (ast-free-vars a bound)) args))))
             (else
              (let loop ((lst (cdr node)) (acc '()))
                (cond
                  ((null? lst) acc)
                  ((pair? lst) (loop (cdr lst) (append acc (ast-free-vars (car lst) bound))))
                  (else acc)))))))))

    (define (collect-join-point-free-vars ast)
      (let ((all-jp-fvs '()))
        (define (scan node)
          (cond
            ((not (pair? node)) #f)
            ((symbol? (car node))
             (case (car node)
               ((JoinLabel)
                (let ((params (caddr node))
                      (body (cadddr node)))
                  (let ((fvs (ast-free-vars body params)))
                    (set! all-jp-fvs (append fvs all-jp-fvs)))
                  (scan body)))
               (else
                (let loop ((lst (cdr node)))
                  (when (pair? lst)
                    (scan (car lst))
                    (loop (cdr lst)))))))
            (else
             (scan (car node))
             (scan (cdr node)))))
        (scan ast)
        (remove-duplicates all-jp-fvs)))

    (define (hex-digit n)
      (if (< n 10)
          (integer->char (+ 48 n))
          (integer->char (+ 55 n))))

    (define (symbol->prefixed-abi-label prefix-chars sym)
      (let* ((str (symbol->string sym))
             (len (string-length str)))
        (let loop ((i 0) (acc prefix-chars))
          (if (>= i len)
              (string->symbol (list->string (reverse acc)))
              (let* ((ch (string-ref str i))
                     (code (char->integer ch)))
                (cond
                  ((or (and (>= code 48) (<= code 57))
                       (and (>= code 65) (<= code 90))
                       (and (>= code 97) (<= code 122)))
                   (loop (+ i 1) (cons ch acc)))
                  ((= code 95) ;; '_' -> '__'
                   (loop (+ i 1) (cons #\_ (cons #\_ acc))))
                  (else
                   (let ((hi (quotient code 16))
                         (lo (remainder code 16)))
                     (loop (+ i 1)
                           (cons (hex-digit lo)
                                 (cons (hex-digit hi)
                                       (cons #\_ acc))))))))))))

    (define (scheme-symbol->abi-label sym)
      (symbol->prefixed-abi-label '(#\_ #\G #\6 #\1 #\S) sym))

    (define (raw-fn-abi-label sym)
      (symbol->prefixed-abi-label '(#\_ #\R #\6 #\1 #\S) sym))

    ;; --- Shared Interprocedural Parameter & Continuation Escape Solver ---
    (define global-proc-params (make-hash-table))
    (define global-param-escapes (make-hash-table))

    (define (contains-var-ast? node target)
      (cond
        ((not (pair? node)) #f)
        ((symbol? (car node))
         (let ((tag (car node)))
           (cond
             ((eq? tag 'Var) (eq? (cadr node) target))
             ((memq tag '(Lit Quote LitSym LitStr Int Flonum Bool Char Null Void)) #f)
             ((eq? tag 'Begin) (any (lambda (x) (contains-var-ast? x target)) (cadr node)))
             ((memq tag '(Let Letrec Program))
              (or (any (lambda (b) (contains-var-ast? (cadr b) target)) (cadr node))
                  (if (memq target (map car (cadr node)))
                      #f
                      (contains-var-ast? (caddr node) target))))
             ((memq tag '(Lambda LambdaRest))
              (let ((vars (cadr node))
                    (body (if (eq? tag 'Lambda) (caddr node) (cadddr node))))
                (if (memq target (if (pair? vars) vars (list vars)))
                    #f
                    (contains-var-ast? body target))))
             (else (any (lambda (x) (contains-var-ast? x target)) (cdr node))))))
        (else
         (or (contains-var-ast? (car node) target)
             (contains-var-ast? (cdr node) target)))))

    (define (collect-parameter-escapes ast globals)
      (let ((proc-params (make-hash-table))
            (param-escapes (make-hash-table))
            (param-dependents (make-hash-table))
            (worklist '()))

        (define (collect-proc-signatures node)
          (if (not (pair? node)) #f
              (let ((tag (car node)))
                (cond
                  ((or (eq? tag 'Let) (eq? tag 'Letrec) (eq? tag 'Program))
                   (let ((bindings (cadr node))
                         (body (caddr node)))
                     (for-each (lambda (b)
                                 (let ((var (car b))
                                       (val (cadr b)))
                                   (if (and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                                       (let ((params (if (eq? (car val) 'Lambda)
                                                         (cadr val)
                                                         (append (cadr val) (list (caddr val))))))
                                         (hash-table-set! proc-params var params)
                                         (for-each (lambda (p) (hash-table-set! param-escapes p #f)) params))
                                       #f)
                                   (collect-proc-signatures val)))
                               bindings)
                     (collect-proc-signatures body)))
                  ((eq? tag 'SetVar)
                   (let ((var (cadr node))
                         (val (caddr node)))
                     (if (and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                         (let ((params (if (eq? (car val) 'Lambda)
                                           (cadr val)
                                           (append (cadr val) (list (caddr val))))))
                           (hash-table-set! proc-params var params)
                           (for-each (lambda (p) (hash-table-set! param-escapes p #f)) params))
                         #f)
                     (collect-proc-signatures val)))
                  ((eq? tag 'Begin)
                   (for-each collect-proc-signatures (cadr node)))
                  (else
                   (for-each collect-proc-signatures (cdr node)))))))

        (define (mark-escaped! p)
          (if (and (hash-table-exists? param-escapes p)
                   (not (hash-table-ref/default param-escapes p #f)))
              (begin
                (hash-table-set! param-escapes p #t)
                (set! worklist (cons p worklist)))
              #f))

        (define (add-dependency! from-param to-param)
          (let ((existing (hash-table-ref/default param-dependents to-param '())))
            (if (not (memq from-param existing))
                (hash-table-set! param-dependents to-param (cons from-param existing))
                #f)))

        (define (scan-expr node active-params in-op?)
          (if (not (pair? node)) #f
              (let ((tag (car node)))
                (cond
                  ((eq? tag 'Var)
                   (let ((sym (cadr node)))
                     (if (and (not in-op?) (memq sym active-params))
                         (mark-escaped! sym)
                         #f)))
                  ((eq? tag 'App)
                   (let ((proc (cadr node))
                         (args (caddr node)))
                     (if (and (pair? proc) (eq? (car proc) 'Var))
                         (let ((target-name (cadr proc)))
                           (if (memq target-name active-params)
                               (for-each (lambda (a) (scan-expr a active-params #f)) args)
                               (let ((target-params (hash-table-ref/default proc-params target-name #f)))
                                 (if target-params
                                     (let loop ((as args) (ps target-params))
                                       (if (and (not (null? as)) (not (null? ps)))
                                           (let ((arg (car as))
                                                 (p (car ps)))
                                             (if (and (pair? arg) (eq? (car arg) 'Var) (memq (cadr arg) active-params))
                                                 (add-dependency! (cadr arg) p)
                                                 (scan-expr arg active-params #f))
                                             (loop (cdr as) (cdr ps)))
                                           (for-each (lambda (a) (scan-expr a active-params #f)) as)))
                                     (for-each (lambda (a) (scan-expr a active-params #f)) args)))))
                         (begin
                           (scan-expr proc active-params #t)
                           (for-each (lambda (a) (scan-expr a active-params #f)) args)))))
                  ((memq tag '(Lambda LambdaRest))
                   (let ((params (if (eq? tag 'Lambda)
                                     (cadr node)
                                     (append (cadr node) (list (caddr node)))))
                         (body (if (eq? tag 'Lambda) (caddr node) (cadddr node))))
                     (scan-expr body (append params active-params) #f)))
                  ((or (eq? tag 'Let) (eq? tag 'Letrec) (eq? tag 'Program))
                   (let ((bindings (cadr node))
                         (body (caddr node)))
                     (for-each (lambda (b) (scan-expr (cadr b) active-params #f)) bindings)
                     (scan-expr body active-params #f)))
                  ((eq? tag 'Begin)
                   (for-each (lambda (child) (scan-expr child active-params #f)) (cadr node)))
                  (else
                   (for-each (lambda (child) (scan-expr child active-params #f)) (cdr node)))))))

        (define (propagate-worklist!)
          (let loop ()
            (if (null? worklist) #f
                (let ((escaped-p (car worklist)))
                  (set! worklist (cdr worklist))
                  (let ((dependents (hash-table-ref/default param-dependents escaped-p '())))
                    (for-each mark-escaped! dependents))
                  (loop)))))

        (collect-proc-signatures ast)
        (scan-expr ast '() #f)
        (propagate-worklist!)
        (set! global-proc-params proc-params)
        (set! global-param-escapes param-escapes)))

    (define (var-escapes-expr? var expr)
      (letrec ((rec (lambda (node in-op?)
                      (cond
                        ((not (pair? node)) #f)
                        (else
                         (let ((tag (car node)))
                           (cond
                             ((eq? tag 'App)
                              (let ((proc (cadr node))
                                    (args (caddr node)))
                                (if (and (pair? proc) (eq? (car proc) 'Var))
                                    (let ((target-name (cadr proc)))
                                      (if (eq? target-name var)
                                          (any (lambda (a) (rec a #f)) args)
                                          (let ((target-params (hash-table-ref/default global-proc-params target-name #f)))
                                            (if target-params
                                                (let loop ((as args) (ps target-params))
                                                  (if (and (not (null? as)) (not (null? ps)))
                                                      (let ((arg (car as))
                                                            (p (car ps)))
                                                        (or (if (and (pair? arg) (eq? (car arg) 'Var) (eq? (cadr arg) var))
                                                                (hash-table-ref/default global-param-escapes p #t)
                                                                (rec arg #f))
                                                            (loop (cdr as) (cdr ps))))
                                                      (any (lambda (a) (rec a #f)) as)))
                                                (or (rec proc #t) (any (lambda (a) (rec a #f)) args))))))
                                    (or (rec proc #t) (any (lambda (a) (rec a #f)) args)))))
                             ((eq? tag 'Var)
                              (and (not in-op?) (eq? (cadr node) var)))
                             ((eq? tag 'SetVar)
                              (or (eq? (cadr node) var)
                                  (rec (caddr node) #f)))
                             ((memq tag '(Lit Quote LitSym LitStr Int Flonum Bool Char Null Void)) #f)
                             ((eq? tag 'Begin)
                              (any (lambda (a) (rec a #f)) (cadr node)))
                             ((or (eq? tag 'Let) (eq? tag 'Letrec) (eq? tag 'Program))
                              (let ((bindings (cadr node))
                                    (body (caddr node)))
                                (or (any (lambda (b) (rec (cadr b) #f)) bindings)
                                    (let ((vars (map car bindings)))
                                      (if (memq var vars)
                                          #f
                                          (rec body #f))))))
                             ((memq tag '(Lambda LambdaRest))
                              (let ((vars (cadr node))
                                    (body (if (eq? tag 'Lambda) (caddr node) (cadddr node))))
                                (if (memq var (if (pair? vars) vars (list vars)))
                                    #f
                                    (contains-var-ast? body var))))
                             (else
                              (any (lambda (a) (rec a #f)) (cdr node))))))))))
        (rec expr #f)))
  ))

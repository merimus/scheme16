(define-library (scheme16 preemption-check)
  (export check-preemption-safety!
          compute-module-invariants
          strip-invariant-markers
          set-invariant-warn-only!
          invariant-warn-only?)
  (import (scheme base)
          (scheme write)
          (scheme cxr)
          (srfi 69)
          (scheme16 context))
  (begin
    (define *warn-invariants-only?* #f)

    (define (set-invariant-warn-only! flag)
      (set! *warn-invariants-only?* (if flag #t #f)))

    (define (invariant-warn-only?)
      *warn-invariants-only?*)

    (define default-yielding-procs
      '(sched-yield thread-yield thread-yield! sys-thread-yield!
        sleep sys-thread-join! sys-condvar-wait!
        mutex-lock! condvar-wait! sys-mutex-lock!
        k-smp-unlock-pause-relock k-smp-unlock-idle-relock k-smp-ap-idle-wait))

    ;; External / stdlib procedures known to allocate on the heap (useful even
    ;; when imported from precompiled .s16i libraries whose bodies aren't in AST).
    (define allocating-builtin-names
      '(cons list vector make-vector make-string make-bytevector
        string-append %string-append %string-append-multi append
        list->vector vector->list string->list list->string
        vector-copy string-copy bytevector-copy bytevector-append
        bytevector->string utf8->string string->utf8 substring
        number->string make-parameter allocate-raw-nursery-object
        call/cc call-with-current-continuation
        call/dc call-with-downward-continuation))

    (define (str-prefix? prefix str)
      (let ((plen (string-length prefix))
            (slen (string-length str)))
        (and (>= slen plen)
             (string=? (substring str 0 plen) prefix))))

    (define (str-suffix? suffix str)
      (let ((slen (string-length str))
            (xlen (string-length suffix)))
        (and (>= slen xlen)
             (string=? (substring str (- slen xlen) slen) suffix))))

    (define (sym-matches-default? sym names)
      (if (memq sym names)
          #t
          (let ((s (symbol->string sym)))
            (and (str-prefix? "lib_" s)
                 (let loop ((ns names))
                   (and (pair? ns)
                        (or (str-suffix? (string-append "_" (symbol->string (car ns))) s)
                            (loop (cdr ns)))))))))

    (define (make-hazard-predicates direct-allocs rest-procs imported-invariants)
      (let ((imp-yielding (let ((e (assq 'yielding imported-invariants))) (if e (cdr e) '())))
            (imp-allocating (let ((e (assq 'allocating imported-invariants))) (if e (cdr e) '())))
            (imp-enable-irq (let ((e (assq 'enable-irq imported-invariants))) (if e (cdr e) '()))))
        (define (is-yielding? sym)
          (if (or (sym-matches-default? sym default-yielding-procs)
                  (memq sym imp-yielding))
              #t
              (let ((s (symbol->string sym)))
                (or (str-prefix? "lib_scheme_thread_mutex-lock" s)
                    (str-prefix? "lib_scheme_thread_thread-yield" s)
                    (str-prefix? "lib_scheme_thread_condvar-wait" s)
                    (proc-has-declaration? sym 'may-yield)))))
        (define (is-enable-irq? sym)
          (or (sym-matches-default? sym '(preempt-enable! cpu-sti! enable-interrupts!))
              (memq sym imp-enable-irq)))
        (define (alloc-target-reasons sym)
          (let ((direct (hash-table-ref/default direct-allocs sym #f)))
            (cond
              (direct direct)
              ((hash-table-ref/default rest-procs sym #f)
               (list "variadic rest-parameter list allocation"))
              ((memq sym allocating-builtin-names)
               (list (string-append "allocating primitive '" (symbol->string sym) "'")))
              ((memq sym imp-allocating)
               (list "allocates in imported procedure"))
              (else #f))))
        (list is-yielding? is-enable-irq? alloc-target-reasons)))

    (define (list-any pred lst)
      (let loop ((xs lst))
        (cond
          ((null? xs) #f)
          ((pred (car xs)) #t)
          (else (loop (cdr xs))))))

    (define (dedupe-symbols lst)
      (let ((ht (make-hash-table 'eq?)))
        (let loop ((xs lst) (acc '()))
          (cond
            ((null? xs) (reverse acc))
            ((hash-table-ref/default ht (car xs) #f)
             (loop (cdr xs) acc))
            (else
             (hash-table-set! ht (car xs) #t)
             (loop (cdr xs) (cons (car xs) acc)))))))

    (define (call-path->string path)
      (if (null? path)
          ""
          (let loop ((lst (cdr path)) (acc (symbol->string (car path))))
            (if (null? lst)
                acc
                (loop (cdr lst) (string-append acc " -> " (symbol->string (car lst))))))))

    (define (emit-invariant-diagnostic! msg)
      (record-compiler-warning! msg)
      (display msg (current-error-port))
      (newline (current-error-port)))

    (define (strip-invariant-markers node)
      (cond
        ((not (pair? node)) node)
        ((not (symbol? (car node)))
         (cons (strip-invariant-markers (car node))
               (strip-invariant-markers (cdr node))))
        (else
         (let ((tag (car node)))
           (cond
             ((memq tag '(Lit Quote LitSym LitStr Int Flonum Bool Char Null Void Var
                          Gensym Halt CpuPause CpuMfence CpuSfence CpuLfence
                          CpuCli CpuSti CpuReadFlags CpuInterruptsEnabled
                          CpuReadCr2 CpuReadCr3 CpuSwapgs PtrNull StaticBufferAddr StaticIncbinAddr StaticAddr InlineAsm InlineAsmOut))
              node)
             ((and (memq tag '(AllowAlloc NoAlloc NoPreempt))
                   (pair? (cdr node)))
              (strip-invariant-markers (cadr node)))
             (else
              (cons tag (map strip-invariant-markers (cdr node)))))))))

    ;; Returns #t if `var` appears anywhere outside direct `(App (Var var) ...)` operator position.
    (define (var-escapes? var node)
      (cond
        ((not (pair? node)) #f)
        ((not (symbol? (car node)))
         (or (var-escapes? var (car node))
             (var-escapes? var (cdr node))))
        (else
         (let ((tag (car node)))
           (cond
             ((eq? tag 'Var) (eq? (cadr node) var))
             ((memq tag '(Lit Quote LitSym LitStr Int Flonum Bool Char Null Void
                          Gensym StaticBufferAddr StaticIncbinAddr StaticAddr InlineAsm InlineAsmOut))
              #f)
             ((eq? tag 'App)
              (let ((op (cadr node))
                    (args (caddr node)))
                (or (and (not (and (pair? op) (eq? (car op) 'Var) (eq? (cadr op) var)))
                         (var-escapes? var op))
                    (list-any (lambda (a) (var-escapes? var a)) args))))
             ((memq tag '(Let Letrec))
              (let ((bindings (cadr node))
                    (body (caddr node)))
                (if (and (eq? tag 'Letrec)
                         (list-any (lambda (b) (eq? (car b) var)) bindings))
                    #f
                    (or (list-any (lambda (b) (var-escapes? var (cadr b))) bindings)
                        (and (or (not (eq? tag 'Let))
                                 (not (list-any (lambda (b) (eq? (car b) var)) bindings)))
                             (var-escapes? var body))))))
             ((eq? tag 'Lambda)
              (let ((params (cadr node))
                    (body (caddr node)))
                (if (memq var params)
                    #f
                    (var-escapes? var body))))
             ((eq? tag 'LambdaRest)
              (let ((fixed (cadr node))
                    (rest (caddr node))
                    (body (cadddr node)))
                (if (or (eq? var rest) (memq var fixed))
                    #f
                    (var-escapes? var body))))
             (else
              (list-any (lambda (x) (var-escapes? var x)) (cdr node))))))))

    ;; Check if an AST expression references any variable in `lex-env` not shadowed inside `node`.
    (define (expr-captures-lex? node bound lex-env)
      (cond
        ((null? lex-env) #f)
        ((not (pair? node)) #f)
        ((not (symbol? (car node)))
         (or (expr-captures-lex? (car node) bound lex-env)
             (expr-captures-lex? (cdr node) bound lex-env)))
        (else
         (let ((tag (car node)))
           (cond
             ((eq? tag 'Var)
              (let ((v (cadr node)))
                (and (not (memq v bound))
                     (memq v lex-env))))
             ((memq tag '(Lit Quote LitSym LitStr Int Flonum Bool Char Null Void
                          Gensym StaticBufferAddr StaticIncbinAddr StaticAddr InlineAsm InlineAsmOut))
              #f)
             ((memq tag '(Let Letrec))
              (let* ((bindings (cadr node))
                     (body (caddr node))
                     (bvars (map car bindings))
                     (inner-bound (append bvars bound)))
                (or (list-any (lambda (b)
                                (expr-captures-lex? (cadr b)
                                                    (if (eq? tag 'Letrec) inner-bound bound)
                                                    lex-env))
                              bindings)
                    (expr-captures-lex? body inner-bound lex-env))))
             ((eq? tag 'Lambda)
              (expr-captures-lex? (caddr node) (append (cadr node) bound) lex-env))
             ((eq? tag 'LambdaRest)
              (expr-captures-lex? (cadddr node) (cons (caddr node) (append (cadr node) bound)) lex-env))
             (else
              (list-any (lambda (x) (expr-captures-lex? x bound lex-env)) (cdr node))))))))

    ;; Analyze an expression for calls and (when `check-alloc?` is #t) allocation hazards.
    ;; Returns `(calls . alloc-reasons)`.
    (define (analyze-expr-hazards expr check-alloc? lex-env direct-self?)
      (let ((calls '())
            (allocs '()))
        (define (add-call! sym)
          (set! calls (cons sym calls)))
        (define (add-alloc! reason)
          (set! allocs (cons reason allocs)))
        (define (scan node env self-direct?)
          (cond
            ((not (pair? node)) #f)
            ((not (symbol? (car node)))
             (scan (car node) env #f)
             (scan (cdr node) env #f))
            (else
             (let ((tag (car node)))
               (cond
                 ((memq tag '(Lit Quote LitSym LitStr Int Flonum Bool Char Null Void
                              Var Gensym Halt CpuPause CpuMfence CpuSfence CpuLfence
                              CpuCli CpuSti CpuReadFlags CpuInterruptsEnabled
                              CpuReadCr2 CpuReadCr3 CpuSwapgs PtrNull StaticBufferAddr StaticIncbinAddr StaticAddr InlineAsm InlineAsmOut))
                  #f)
                 ((eq? tag 'AllowAlloc)
                  (when (not check-alloc?)
                    (scan (cadr node) env #f)))
                 ((memq tag '(NoAlloc NoPreempt))
                  (scan (cadr node) env #f))
                 ((eq? tag 'Cons)
                  (when check-alloc? (add-alloc! "pair allocation (cons)"))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((eq? tag 'AllocateRawNurseryObject)
                  (when check-alloc? (add-alloc! "nursery object allocation"))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((memq tag '(StringAppend BytevectorSliceToString CodeToString))
                  (when check-alloc? (add-alloc! "string allocation"))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((eq? tag 'BignumMake)
                  (when check-alloc? (add-alloc! "bignum allocation"))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((memq tag '(CallCC CallDC))
                  (when check-alloc? (add-alloc! "continuation allocation"))
                  (add-call! (if (eq? tag 'CallCC) 'call/cc 'call/dc))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((eq? tag 'CollectGarbage)
                  (when check-alloc? (add-alloc! "garbage collection trigger (collect-garbage)"))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((memq tag '(SysThreadMake SysMutexMake SysCondvarMake))
                  (when check-alloc? (add-alloc! "runtime sync/thread allocation"))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((memq tag '(FlPlus FlMinus FlTimes FlDiv IntegerToFlonum
                              Sin Cos Tan Asin Acos Atan Atan2 Log Exp Sqrt))
                  (when check-alloc? (add-alloc! "flonum box allocation"))
                  (for-each (lambda (x) (scan x env #f)) (cdr node)))
                 ((eq? tag 'ForeignCall)
                  (let* ((c-sym-node (cadr node))
                         (c-sym (if (and (pair? c-sym-node) (eq? (car c-sym-node) 'LitStr))
                                    (cadr c-sym-node)
                                    "foreign-call")))
                    (when check-alloc?
                      (add-alloc! (string-append "non-leaf define-foreign call '" c-sym "'"))))
                  (for-each (lambda (x) (scan x env #f)) (cdddr node)))
                 ((eq? tag 'ForeignCallLeaf)
                  (for-each (lambda (x) (scan x env #f)) (cdddr node)))
                 ((eq? tag 'App)
                  (let ((op (cadr node))
                        (args (caddr node)))
                    (when (and (pair? op) (eq? (car op) 'Var))
                      (let ((sym (cadr op)))
                        (add-call! sym)
                        (when (and check-alloc? (memq sym allocating-builtin-names))
                          (add-alloc! (string-append "allocating primitive '" (symbol->string sym) "'")))))
                    (scan op env (and (pair? op) (eq? (car op) 'Lambda)))
                    (for-each (lambda (a) (scan a env #f)) args)))
                 ((eq? tag 'Let)
                  (let* ((bindings (cadr node))
                         (body (caddr node))
                         (new-env (append (map car bindings) env)))
                    (for-each (lambda (b)
                                (let ((bvar (car b))
                                      (brhs (cadr b)))
                                  (let ((lam-direct?
                                         (and (pair? brhs)
                                              (eq? (car brhs) 'Lambda)
                                              (not (var-escapes? bvar body)))))
                                    (scan brhs env lam-direct?))))
                              bindings)
                    (scan body new-env #f)))
                 ((eq? tag 'Letrec)
                  (let* ((bindings (cadr node))
                         (body (caddr node))
                         (new-env (append (map car bindings) env)))
                    (for-each (lambda (b)
                                (let ((bvar (car b))
                                      (brhs (cadr b)))
                                  (let ((lam-direct?
                                         (and (pair? brhs)
                                              (eq? (car brhs) 'Lambda)
                                              (not (var-escapes? bvar (list 'Begin (cons body (map cadr bindings))))))))
                                    (scan brhs new-env lam-direct?))))
                              bindings)
                    (scan body new-env #f)))
                 ((eq? tag 'Lambda)
                  (let ((params (cadr node))
                        (body (caddr node)))
                    (when (and check-alloc?
                               (not self-direct?)
                               (expr-captures-lex? body params env))
                      (add-alloc! "escaping closure allocation"))
                    (scan body (append params env) #f)))
                 ((eq? tag 'LambdaRest)
                  (let ((fixed (cadr node))
                        (rest (caddr node))
                        (body (cadddr node)))
                    (when check-alloc?
                      (add-alloc! "variadic rest-arg list allocation"))
                    (scan body (cons rest (append fixed env)) #f)))
                 (else
                  (for-each (lambda (x) (scan x env #f)) (cdr node))))))))
        (scan expr lex-env direct-self?)
        (cons (dedupe-symbols calls) allocs)))

    (define (build-graphs ast)
      (let ((call-graph (make-hash-table 'eq?))
            (alloc-graph (make-hash-table 'eq?))
            (direct-allocs (make-hash-table 'eq?))
            (rest-procs (make-hash-table 'eq?))
            (proc-asts (make-hash-table 'eq?))
            (declared-internals '()))
        (define (record-proc! name lam-node lex-env)
          (let* ((is-rest? (eq? (car lam-node) 'LambdaRest))
                 (params (if is-rest?
                             (cons (caddr lam-node) (cadr lam-node))
                             (cadr lam-node)))
                 (body (if is-rest? (cadddr lam-node) (caddr lam-node)))
                 (p-res (analyze-expr-hazards body #f (append params lex-env) #t))
                 (a-res (analyze-expr-hazards body #t (append params lex-env) #t))
                 (reasons (if is-rest?
                              (cons "variadic rest-parameter list allocation" (cdr a-res))
                              (cdr a-res))))
            (when is-rest?
              (hash-table-set! rest-procs name #t))
            (hash-table-set! proc-asts name (cons lam-node lex-env))
            (hash-table-set! call-graph name (car p-res))
            (hash-table-set! alloc-graph name (car a-res))
            (when (pair? reasons)
              (hash-table-set! direct-allocs name reasons))))
        (define (scan-internals node env)
          (cond
            ((not (pair? node)) #f)
            ((not (symbol? (car node)))
             (scan-internals (car node) env)
             (scan-internals (cdr node) env))
            (else
             (let ((tag (car node)))
               (cond
                 ((memq tag '(Lit Quote LitSym LitStr Int Flonum Bool Char Null Void Var Gensym StaticBufferAddr StaticIncbinAddr StaticAddr InlineAsm InlineAsmOut)) #f)
                 ((eq? tag 'Letrec)
                  (let* ((bindings (cadr node))
                         (body (caddr node))
                         (new-env (append (map car bindings) env)))
                    (for-each (lambda (b)
                                (let ((v (car b))
                                      (rhs (cadr b)))
                                  (when (and (pair? rhs) (memq (car rhs) '(Lambda LambdaRest)))
                                    (let ((decls (get-proc-declarations v)))
                                      (when (pair? decls)
                                        (set! declared-internals (cons (cons v decls) declared-internals))
                                        (record-proc! v rhs env))))
                                  (scan-internals rhs new-env)))
                              bindings)
                    (scan-internals body new-env)))
                 ((eq? tag 'Let)
                  (let* ((bindings (cadr node))
                         (body (caddr node))
                         (new-env (append (map car bindings) env)))
                    (for-each (lambda (b) (scan-internals (cadr b) env)) bindings)
                    (scan-internals body new-env)))
                 ((eq? tag 'Lambda)
                  (scan-internals (caddr node) (append (cadr node) env)))
                 ((eq? tag 'LambdaRest)
                  (scan-internals (cadddr node) (cons (caddr node) (append (cadr node) env))))
                 (else
                  (for-each (lambda (x) (scan-internals x env)) (cdr node))))))))
        (when (and (pair? ast) (eq? (car ast) 'Program))
          (for-each
            (lambda (b)
              (let ((var (car b))
                    (val (cadr b)))
                (when (and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                  (record-proc! var val '())
                  (let ((body (if (eq? (car val) 'LambdaRest) (cadddr val) (caddr val)))
                        (params (if (eq? (car val) 'LambdaRest)
                                    (cons (caddr val) (cadr val))
                                    (cadr val))))
                    (scan-internals body params)))))
            (cadr ast)))
        (list call-graph alloc-graph direct-allocs rest-procs declared-internals proc-asts)))

    (define (find-path-to-target start target? cg)
      (let ((visited (make-hash-table 'eq?)))
        (hash-table-set! visited start #t)
        (let bfs ((queue (list (list start))))
          (if (null? queue)
              #f
              (let* ((path (car queue))
                     (curr (car path))
                     (callees (hash-table-ref/default cg curr '())))
                (let check-callees ((cs callees) (next-paths '()))
                  (if (null? cs)
                      (bfs (append (cdr queue) (reverse next-paths)))
                      (let ((c (car cs)))
                        (cond
                          ((target? c)
                           (reverse (cons c path)))
                          ((not (hash-table-ref/default visited c #f))
                           (hash-table-set! visited c #t)
                           (check-callees (cdr cs) (cons (cons c path) next-paths)))
                          (else
                           (check-callees (cdr cs) next-paths)))))))))))

    (define (check-preemption-safety! ast . opt-args)
      (let* ((imported-invariants (if (pair? opt-args) (car opt-args) '()))
             (graphs (build-graphs ast))
             (cg (list-ref graphs 0))
             (alloc-g (list-ref graphs 1))
             (direct-allocs (list-ref graphs 2))
             (rest-procs (list-ref graphs 3))
             (declared-internals (list-ref graphs 4))
             (proc-asts (list-ref graphs 5))
             (imp-raw-fn (let ((e (assq 'raw-fn imported-invariants))) (if e (cdr e) '())))
             (ctx (current-compiler-context))
             (decls-ht (compiler-context-declarations ctx))
             (preds (make-hazard-predicates direct-allocs rest-procs imported-invariants))
             (is-yielding? (car preds))
             (is-enable-irq? (cadr preds))
             (alloc-target-reasons (caddr preds))
             (violations 0))

        (define (report! msg)
          (set! violations (+ violations 1))
          (emit-invariant-diagnostic! msg))

        (define (contains-cpu-cli? node)
          (cond
            ((not (pair? node)) #f)
            ((eq? (car node) 'CpuCli) #t)
            ((not (symbol? (car node)))
             (or (contains-cpu-cli? (car node)) (contains-cpu-cli? (cdr node))))
            ((memq (car node) '(Lambda LambdaRest Quote Lit)) #f)
            (else (list-any contains-cpu-cli? (cdr node)))))

        (define (check-critical-region! proc-label exprs)
          (let* ((res (analyze-expr-hazards (cons 'Begin (list exprs)) #f '() #f))
                 (direct-calls (car res)))
            (let ((seen-targets (make-hash-table 'eq?)))
              (for-each
                (lambda (c)
                  (let ((path (if (is-yielding? c)
                                  (list c)
                                  (find-path-to-target c is-yielding? cg))))
                    (when path
                      (let ((target (car (reverse path))))
                        (unless (hash-table-ref/default seen-targets target #f)
                          (hash-table-set! seen-targets target #t)
                          (report!
                            (string-append "REENTRANCY HAZARD: critical section"
                                           (if proc-label (string-append " in '" proc-label "'") "")
                                           " calls yielding procedure '"
                                           (symbol->string target) "' (call path: "
                                           (call-path->string path) ")")))))))
                direct-calls))))

        (define (check-no-alloc-block! proc-label body lex-env)
          (let* ((res (analyze-expr-hazards body #t lex-env #f))
                 (direct-calls (car res))
                 (direct-reasons (cdr res)))
            (if (pair? direct-reasons)
                (report!
                  (string-append "ALLOCATION HAZARD: without-allocations block"
                                 (if proc-label (string-append " in '" proc-label "'") "")
                                 " allocates directly (" (car direct-reasons) ")"))
                (let loop ((cs direct-calls))
                  (when (pair? cs)
                    (let* ((c (car cs))
                           (path (if (alloc-target-reasons c)
                                     (list c)
                                     (find-path-to-target c alloc-target-reasons alloc-g))))
                      (if path
                          (let* ((target (car (reverse path)))
                                 (reasons (alloc-target-reasons target))
                                 (reason (if (pair? reasons) (car reasons) "allocation")))
                            (report!
                              (string-append "ALLOCATION HAZARD: without-allocations block"
                                             (if proc-label (string-append " in '" proc-label "'") "")
                                             " allocates via '" (symbol->string target)
                                             "' (" reason ") (call path: "
                                             (call-path->string path) ")")))
                          (loop (cdr cs)))))))))

        (define (check-declared-proc! sym tags)
          (when (or (memq 'critical-section tags) (memq 'no-preempt tags))
            (let ((yield-path (find-path-to-target sym is-yielding? cg)))
              (when yield-path
                (let ((target (car (reverse yield-path))))
                  (report!
                    (string-append "REENTRANCY HAZARD: procedure '" (symbol->string sym)
                                   "' declared critical-section/no-preempt calls yielding procedure '"
                                   (symbol->string target) "' (call path: "
                                   (call-path->string yield-path) ")"))))))
          (when (memq 'interrupt-handler tags)
            (let ((yield-path (find-path-to-target sym is-yielding? cg)))
              (when yield-path
                (let ((target (car (reverse yield-path))))
                  (report!
                    (string-append "REENTRANCY HAZARD: interrupt handler '" (symbol->string sym)
                                   "' calls yielding procedure '"
                                   (symbol->string target) "' (call path: "
                                   (call-path->string yield-path) ")")))))
            (let ((enable-path (find-path-to-target sym is-enable-irq? cg)))
              (when enable-path
                (let ((target (car (reverse enable-path))))
                  (report!
                    (string-append "REENTRANCY HAZARD: interrupt handler '" (symbol->string sym)
                                   "' calls " (symbol->string target)
                                   " (re-enables interrupts) (call path: "
                                   (call-path->string enable-path) ")"))))))
          (when (memq 'no-alloc tags)
            (let ((self-reasons (hash-table-ref/default direct-allocs sym #f)))
              (if (pair? self-reasons)
                  (report!
                    (string-append "ALLOCATION HAZARD: procedure '" (symbol->string sym)
                                   "' declared no-alloc allocates directly (" (car self-reasons) ")"))
                  (let ((alloc-path (find-path-to-target sym alloc-target-reasons alloc-g)))
                    (when alloc-path
                      (let* ((target (car (reverse alloc-path)))
                             (reasons (alloc-target-reasons target))
                             (reason (if (pair? reasons) (car reasons) "allocation")))
                        (report!
                          (string-append "ALLOCATION HAZARD: procedure '" (symbol->string sym)
                                         "' declared no-alloc allocates via '" (symbol->string target)
                                         "' (" reason ") (call path: "
                                         (call-path->string alloc-path) ")"))))))))
          (when (memq 'raw-fn tags)
            (let ((entry (hash-table-ref/default proc-asts sym #f)))
              (when entry
                (check-raw-fn-proc! sym (car entry) (cdr entry))))))

        (define raw-fn-forbidden-tags
          '(AllowAlloc LambdaRest SetVar ForeignCall
            Cons MakeVector MakeBytevector MakeString AllocateRawNurseryObject
            StringAppend BytevectorSliceToString CodeToString BignumMake
            VectorSet SetCar SetCdr AtomicStore AtomicCas HeapSet
            BytevectorCopy BytevectorU8Set BignumSet StringSetInt
            CallCC CallDC WithExceptionHandler Raise Error Exit
            CollectGarbage TriggerStackmapDump RegisterBignumHandler
            SysOpen SysRead SysWrite SysClose SysExit
            SysThreadMake SysThreadStart SysThreadYield SysThreadJoin
            SysMutexMake SysMutexLock SysMutexUnlock
            SysCondvarMake SysCondvarWait SysCondvarSignal SysCondvarBroadcast
            Gensym CurrentSecond CurrentJiffy CommandLine
            GetEnvironmentVariable FileExists DeleteFile SymbolToString StringToSymbol
            Flonum FlPlus FlMinus FlTimes FlDiv FlLt FlGt FlLe FlGe FlEq
            FlonumP NanP InfiniteP FiniteP FlonumToInteger IntegerToFlonum
            Sin Cos Tan Asin Acos Atan Atan2 Log Exp Sqrt))

        (define (check-raw-fn-proc! sym lam-node lex-env)
          (define (fail! reason)
            (report!
              (string-append "RAW-FN VIOLATION: procedure '" (symbol->string sym)
                             "' " reason)))
          (define (check-expr node local-procs self-direct?)
            (cond
              ((not (pair? node)) #f)
              ((not (symbol? (car node)))
               (check-expr (car node) local-procs #f)
               (check-expr (cdr node) local-procs #f))
              (else
               (let ((tag (car node)))
                 (cond
                   ((memq tag '(Lit Quote LitSym LitStr Int Bool Char Null Void
                                Var CpuPause CpuMfence CpuSfence CpuLfence
                                CpuCli CpuSti CpuReadFlags CpuInterruptsEnabled
                                CpuReadCr2 CpuReadCr3 CpuSwapgs PtrNull
                                StaticBufferAddr StaticIncbinAddr StaticAddr InlineAsm InlineAsmOut))
                    #f)
                   ((memq tag raw-fn-forbidden-tags)
                    (fail! (string-append "uses forbidden construct '" (symbol->string tag) "'")))
                   ((eq? tag 'Lambda)
                    (if self-direct?
                        (check-expr (caddr node) local-procs #f)
                        (fail! "creates a non-direct closure/lambda (requires heap allocation)")))
                   ((eq? tag 'Let)
                    (let* ((bindings (cadr node))
                           (body (caddr node))
                           (new-lp (let loop ((bs bindings) (acc local-procs))
                                     (if (null? bs)
                                         acc
                                         (let ((bvar (caar bs))
                                               (brhs (cadar bs)))
                                           (if (and (pair? brhs)
                                                    (eq? (car brhs) 'Lambda)
                                                    (not (var-escapes? bvar body)))
                                               (loop (cdr bs) (cons bvar acc))
                                               (loop (cdr bs) acc)))))))
                      (for-each (lambda (b)
                                  (let ((bvar (car b))
                                        (brhs (cadr b)))
                                    (check-expr brhs local-procs (memq bvar new-lp))))
                                bindings)
                      (check-expr body new-lp #f)))
                   ((eq? tag 'Letrec)
                    (let* ((bindings (cadr node))
                           (body (caddr node))
                           (scope (list 'Begin (cons body (map cadr bindings))))
                           (new-lp (let loop ((bs bindings) (acc local-procs))
                                     (if (null? bs)
                                         acc
                                         (let ((bvar (caar bs))
                                               (brhs (cadar bs)))
                                           (if (and (pair? brhs)
                                                    (eq? (car brhs) 'Lambda)
                                                    (not (var-escapes? bvar scope)))
                                               (loop (cdr bs) (cons bvar acc))
                                               (loop (cdr bs) acc)))))))
                      (for-each (lambda (b)
                                  (let ((bvar (car b))
                                        (brhs (cadr b)))
                                    (check-expr brhs new-lp (memq bvar new-lp))))
                                bindings)
                      (check-expr body new-lp #f)))
                   ((eq? tag 'ForeignCallLeaf)
                    (for-each (lambda (x) (check-expr x local-procs #f)) (cdddr node)))
                   ((eq? tag 'App)
                    (let ((op (cadr node))
                          (args (caddr node)))
                      (cond
                        ((and (pair? op) (eq? (car op) 'Lambda))
                         (check-expr op local-procs #t))
                        ((and (pair? op) (eq? (car op) 'Var))
                         (let* ((target (cadr op))
                                (s (symbol->string target))
                                (slen (string-length s))
                                (base-op
                                 (cond
                                   ((and (> slen 16)
                                         (string=? (substring s 0 16) "lib_scheme_base_"))
                                    (string->symbol (substring s 16 slen)))
                                   ((and (> slen 23)
                                         (string=? (substring s 0 23) "lib_sagos_core_prelude_"))
                                    (string->symbol (substring s 23 slen)))
                                   (else target)))
                                (argc (length args))
                                (is-raw-fn-inline-op?
                                 (cond
                                   ((memq base-op '(+ *)) #t)
                                   ((memq base-op '(- = < > <= >=)) (>= argc 1))
                                   ((memq base-op '(binary-+ binary-- binary-* binary-=
                                                    binary-< binary-> binary-<= binary->=))
                                    (= argc 2))
                                   ((memq base-op '(not zero? positive? negative? abs square
                                                    boolean? integer? null? symbol? char?
                                                    pair? vector? bytevector? string?
                                                    procedure? flonum?))
                                    (= argc 1))
                                   (else #f))))
                           (unless (or is-raw-fn-inline-op?
                                       (memq target local-procs)
                                       (eq? target sym)
                                       (proc-has-declaration? target 'raw-fn)
                                       (memq target imp-raw-fn))
                             (fail! (string-append "calls non-raw-fn procedure '" (symbol->string target) "'")))))
                        (else
                         (fail! "performs indirect/dynamic closure call")))
                      (for-each (lambda (a) (check-expr a local-procs #f)) args)))
                   (else
                    (for-each (lambda (x) (check-expr x local-procs #f)) (cdr node))))))))
          (if (eq? (car lam-node) 'LambdaRest)
              (fail! "cannot have variadic rest parameter (requires heap pair allocation)")
              (check-expr (caddr lam-node) '() #f)))

        (define (contains-node-tag? node target-tag)
          (cond
            ((not (pair? node)) #f)
            ((eq? (car node) target-tag) #t)
            ((not (symbol? (car node)))
             (or (contains-node-tag? (car node) target-tag)
                 (contains-node-tag? (cdr node) target-tag)))
            ((memq (car node) '(Lambda LambdaRest Quote Lit)) #f)
            (else
             (list-any (lambda (x) (contains-node-tag? x target-tag)) (cdr node)))))

        (define (unbalanced-cpu-cli? node)
          (and (contains-cpu-cli? node)
               (not (contains-node-tag? node 'NoPreempt))
               (not (contains-node-tag? node 'CpuRestoreFlags))
               (not (contains-node-tag? node 'CpuSti))))

        (define (scan-blocks node proc-label skip-cli-check? env)
          (cond
            ((not (pair? node)) #f)
            ((not (symbol? (car node)))
             (scan-blocks (car node) proc-label skip-cli-check? env)
             (scan-blocks (cdr node) proc-label skip-cli-check? env))
            (else
             (let ((tag (car node)))
               (cond
                 ((eq? tag 'NoPreempt)
                  (check-critical-region! proc-label (list (cadr node)))
                  (scan-blocks (cadr node) proc-label #t env))
                 ((eq? tag 'NoAlloc)
                  (check-no-alloc-block! proc-label (cadr node) env)
                  (scan-blocks (cadr node) proc-label skip-cli-check? env))
                 ((eq? tag 'AllowAlloc)
                  (scan-blocks (cadr node) proc-label skip-cli-check? env))
                 ((eq? tag 'Lambda)
                  (scan-blocks (caddr node) proc-label skip-cli-check? (append (cadr node) env)))
                 ((eq? tag 'LambdaRest)
                  (scan-blocks (cadddr node) proc-label skip-cli-check? (cons (caddr node) (append (cadr node) env))))
                 ((eq? tag 'Letrec)
                  (let* ((bindings (cadr node))
                         (body (caddr node))
                         (new-env (append (map car bindings) env)))
                    (for-each (lambda (b) (scan-blocks (cadr b) proc-label skip-cli-check? new-env)) bindings)
                    (scan-blocks body proc-label skip-cli-check? new-env)))
                 ((eq? tag 'Begin)
                  (let ((exprs (cadr node)))
                    (when (not skip-cli-check?)
                      (let loop ((lst exprs) (in-cs? #f) (cs-exprs '()))
                        (cond
                          ((null? lst)
                           (when (and in-cs?
                                      (not (null? cs-exprs))
                                      (not (list-any (lambda (e) (contains-node-tag? e 'NoPreempt)) cs-exprs)))
                             (check-critical-region! proc-label (reverse cs-exprs))))
                          ((unbalanced-cpu-cli? (car lst))
                           (loop (cdr lst) #t cs-exprs))
                          ((or (contains-node-tag? (car lst) 'CpuRestoreFlags)
                               (contains-node-tag? (car lst) 'CpuSti))
                           (when (and in-cs?
                                      (not (null? cs-exprs))
                                      (not (list-any (lambda (e) (contains-node-tag? e 'NoPreempt)) cs-exprs)))
                             (check-critical-region! proc-label (reverse cs-exprs)))
                           (loop (cdr lst) #f '()))
                          (else
                           (if in-cs?
                               (loop (cdr lst) #t (cons (car lst) cs-exprs))
                               (loop (cdr lst) #f '()))))))
                    (for-each (lambda (x) (scan-blocks x proc-label skip-cli-check? env)) exprs)))
                 ((eq? tag 'Let)
                  (let* ((bindings (cadr node))
                         (body (caddr node))
                         (new-env (append (map car bindings) env)))
                    (if (and (not skip-cli-check?)
                             (not (null? bindings))
                             (pair? body) (eq? (car body) 'Let)
                             (unbalanced-cpu-cli? (cadr node)))
                        (begin
                          (when (not (contains-node-tag? body 'NoPreempt))
                            (check-critical-region! proc-label (list body)))
                          (for-each (lambda (b) (scan-blocks (cadr b) proc-label skip-cli-check? env)) bindings)
                          (scan-blocks body proc-label #t new-env))
                        (begin
                          (for-each (lambda (b) (scan-blocks (cadr b) proc-label skip-cli-check? env)) bindings)
                          (scan-blocks body proc-label skip-cli-check? new-env)))))
                 (else
                  (for-each (lambda (x) (scan-blocks x proc-label skip-cli-check? env)) (cdr node))))))))

        ;; 1. Check declared top-level procedures
        (for-each
          (lambda (sym)
            (check-declared-proc! sym (hash-table-ref/default decls-ht sym '())))
          (hash-table-keys decls-ht))

        ;; 2. Check declared internal procedures not already visited at top-level
        (for-each
          (lambda (entry)
            (unless (hash-table-ref/default decls-ht (car entry) #f)
              (check-declared-proc! (car entry) (cdr entry))))
          declared-internals)

        ;; 3. Check inline block regions (`NoPreempt`, `NoAlloc`, and legacy `CpuCli`)

        (when (and (pair? ast) (eq? (car ast) 'Program))
          (for-each
            (lambda (b)
              (scan-blocks (cadr b) (symbol->string (car b)) #f '()))
            (cadr ast))
          (scan-blocks (caddr ast) #f #f '()))

        (when (> violations 0)
          (flush-output-port (current-error-port)))
        (or (= violations 0) *warn-invariants-only?*)))

    (define (compute-module-invariants ast . opt-args)
      (let* ((exported-syms (if (pair? opt-args) (car opt-args) #f))
             (imported-invariants (if (and (pair? opt-args) (pair? (cdr opt-args))) (cadr opt-args) '()))
             (graphs (build-graphs ast))
             (cg (list-ref graphs 0))
             (alloc-g (list-ref graphs 1))
             (direct-allocs (list-ref graphs 2))
             (rest-procs (list-ref graphs 3))
             (preds (make-hazard-predicates direct-allocs rest-procs imported-invariants))
             (is-yielding? (car preds))
             (is-enable-irq? (cadr preds))
             (alloc-target-reasons (caddr preds))
             (imp-raw-fn (let ((e (assq 'raw-fn imported-invariants))) (if e (cdr e) '())))
             (raw-candidates (if exported-syms
                                 (append exported-syms (hash-table-keys cg))
                                 (hash-table-keys cg)))
             (seen (make-hash-table 'eq?))
             (yielding-acc '())
             (allocating-acc '())
             (enable-irq-acc '())
             (raw-fn-acc '()))
        (for-each
          (lambda (sym)
            (when (and (symbol? sym) (not (hash-table-ref/default seen sym #f)))
              (hash-table-set! seen sym #t)
              (when (or (is-yielding? sym)
                        (find-path-to-target sym is-yielding? cg))
                (set! yielding-acc (cons sym yielding-acc)))
              (when (or (alloc-target-reasons sym)
                        (find-path-to-target sym alloc-target-reasons alloc-g))
                (set! allocating-acc (cons sym allocating-acc)))
              (when (or (is-enable-irq? sym)
                        (find-path-to-target sym is-enable-irq? cg))
                (set! enable-irq-acc (cons sym enable-irq-acc)))
              (when (or (proc-has-declaration? sym 'raw-fn)
                        (memq sym imp-raw-fn))
                (set! raw-fn-acc (cons sym raw-fn-acc)))))
          raw-candidates)
        (list (cons 'yielding (reverse yielding-acc))
              (cons 'allocating (reverse allocating-acc))
              (cons 'enable-irq (reverse enable-irq-acc))
              (cons 'raw-fn (reverse raw-fn-acc)))))
  ))

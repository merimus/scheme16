(define-library (scheme16 preemption-check)
  (export check-preemption-safety!
          build-call-graph
          find-path-to-target)
  (import (scheme base)
          (scheme write)
          (scheme cxr)
          (srfi 69)
          (scheme16 context))
  (begin
    (define default-yielding-procs
      '(sched-yield thread-yield sys-thread-yield! sleep sys-thread-join! sys-condvar-wait!))

    (define (str-prefix? prefix str)
      (let ((plen (string-length prefix))
            (slen (string-length str)))
        (and (>= slen plen)
             (string=? prefix (substring str 0 plen)))))

    (define (call-path->string path)
      (let loop ((p path) (acc ""))
        (if (null? p)
            acc
            (let* ((sym-str (symbol->string (car p)))
                   (new-acc (if (string=? acc "")
                                sym-str
                                (string-append acc " -> " sym-str))))
              (loop (cdr p) new-acc)))))

    (define (display-warning msg)
      (let ((port (current-error-port)))
        (display msg port)
        (newline port)))

    (define (collect-calls-from-expr expr)
      (let ((calls '()))
        (define (rec node)
          (when (pair? node)
            (let ((tag (car node)))
              (cond
                ((eq? tag 'App)
                 (let ((op (cadr node)))
                   (if (and (pair? op) (eq? (car op) 'Var))
                       (let ((callee (cadr op)))
                         (if (not (memq callee calls))
                             (set! calls (cons callee calls))))))
                 (for-each rec (cdr node)))
                ((eq? tag 'CpuCli)
                 (if (not (memq 'cpu-cli! calls))
                     (set! calls (cons 'cpu-cli! calls))))
                ((memq tag '(Let Letrec Program))
                 (let ((bindings (cadr node))
                       (body (caddr node)))
                   (for-each (lambda (b)
                               (if (and (pair? b) (pair? (cdr b)))
                                   (rec (cadr b))))
                             bindings)
                   (rec body)))
                ((eq? tag 'Lambda)
                 (rec (caddr node)))
                ((eq? tag 'LambdaRest)
                 (rec (cadddr node)))
                (else
                 (for-each (lambda (child)
                             (if (pair? child) (rec child)))
                           node))))))
        (rec expr)
        calls))

    (define (build-call-graph ast)
      (let ((cg (make-hash-table eq?)))
        (define (scan node)
          (cond
            ((not (pair? node)) #f)
            (else
             (let ((tag (car node)))
               (cond
                 ((eq? tag 'Program)
                  (let ((bindings (cadr node))
                        (body (caddr node)))
                    (for-each (lambda (b)
                                (let ((var (car b))
                                      (val (cadr b)))
                                  (hash-table-set! cg var (collect-calls-from-expr val))
                                  (scan val)))
                              bindings)
                    (hash-table-set! cg '*top-level* (collect-calls-from-expr body))
                    (scan body)))
                 ((memq tag '(Let Letrec))
                  (let ((bindings (cadr node))
                        (body (caddr node)))
                    (for-each (lambda (b)
                                (let ((var (car b))
                                      (val (cadr b)))
                                  (when (and (pair? val) (memq (car val) '(Lambda LambdaRest)))
                                    (hash-table-set! cg var (collect-calls-from-expr val)))
                                  (scan val)))
                              bindings)
                    (scan body)))
                 ((eq? tag 'Lambda)
                  (scan (caddr node)))
                 ((eq? tag 'LambdaRest)
                  (scan (cadddr node)))
                 (else
                  (for-each (lambda (child)
                              (if (pair? child) (scan child)))
                            node)))))))
        (scan ast)
        cg))

    (define (find-path-to-target start target? cg)
      (let ((visited (make-hash-table eq?)))
        (let dfs ((curr start) (path (list start)))
          (if (target? curr)
              path
              (begin
                (hash-table-set! visited curr #t)
                (let loop ((neighbors (hash-table-ref/default cg curr '())))
                  (if (null? neighbors)
                      #f
                      (let ((nxt (car neighbors)))
                        (if (target? nxt)
                            (append path (list nxt))
                            (if (hash-table-ref/default visited nxt #f)
                                (loop (cdr neighbors))
                                (let ((res (dfs nxt (append path (list nxt)))))
                                  (if res
                                      res
                                      (loop (cdr neighbors))))))))))))))

    (define (check-preemption-safety! ast)
      (let* ((ctx (current-compiler-context))
             (decls (compiler-context-declarations ctx))
             (cg (build-call-graph ast))
             (warned (make-hash-table eq?)))
        (define (is-yielding? sym)
          (or (memq sym default-yielding-procs)
              (let ((tags (hash-table-ref/default decls sym '())))
                (or (memq 'yields tags) (memq 'blocking tags)))))

        ;; 1. Check explicitly declared procedures
        (hash-table-walk
          decls
          (lambda (name tags)
            (cond
              ;; 1a. Critical section / No preemption: must not yield
              ((or (memq 'critical-section tags) (memq 'no-preempt tags))
               (let ((path (find-path-to-target name is-yielding? cg)))
                 (when path
                   (hash-table-set! warned name #t)
                   (let* ((yielding-sym (let loop ((p path))
                                          (if (null? (cdr p)) (car p) (loop (cdr p)))))
                          (str-name (if (symbol? name) (symbol->string name) "unknown"))
                          (msg (string-append
                                 "[scheme16 warning] REENTRANCY HAZARD: procedure '"
                                 str-name
                                 "' declared critical-section/no-preempt calls yielding procedure '"
                                 (symbol->string yielding-sym)
                                 "' (call path: "
                                 (call-path->string path)
                                 ")")))
                     (record-compiler-warning! msg)
                     (display-warning msg)))))

              ;; 1b. Interrupt handler: must not yield and must not call preempt-enable!
              ((memq 'interrupt-handler tags)
               (let ((path-yield (find-path-to-target name is-yielding? cg))
                     (path-preempt (find-path-to-target name (lambda (s) (eq? s 'preempt-enable!)) cg)))
                 (when path-yield
                   (hash-table-set! warned name #t)
                   (let* ((yielding-sym (let loop ((p path-yield))
                                          (if (null? (cdr p)) (car p) (loop (cdr p)))))
                          (msg (string-append
                                 "[scheme16 warning] REENTRANCY HAZARD: interrupt handler '"
                                 (symbol->string name)
                                 "' calls yielding procedure '"
                                 (symbol->string yielding-sym)
                                 "' (call path: "
                                 (call-path->string path-yield)
                                 ")")))
                     (record-compiler-warning! msg)
                     (display-warning msg)))
                 (when path-preempt
                   (hash-table-set! warned name #t)
                   (let ((msg (string-append
                                "[scheme16 warning] REENTRANCY HAZARD: interrupt handler '"
                                (symbol->string name)
                                "' calls preempt-enable! directly or transitively (call path: "
                                (call-path->string path-preempt)
                                ")")))
                     (record-compiler-warning! msg)
                     (display-warning msg))))))))

        ;; 2. Check procedures or blocks using (cpu-cli!)
        (hash-table-walk
          cg
          (lambda (caller callees)
            (if (and (not (hash-table-ref/default warned caller #f))
                     (memq 'cpu-cli! callees))
                (let ((path (find-path-to-target caller is-yielding? cg)))
                  (when path
                    (hash-table-set! warned caller #t)
                    (let* ((yielding-sym (let loop ((p path))
                                           (if (null? (cdr p)) (car p) (loop (cdr p)))))
                           (caller-str (if (symbol? caller) (symbol->string caller) "unknown"))
                           (msg (if (eq? caller '*top-level*)
                                    (string-append
                                      "[scheme16 warning] REENTRANCY HAZARD: critical section calls yielding procedure '"
                                      (symbol->string yielding-sym)
                                      "' (call path: "
                                      (call-path->string path)
                                      ")")
                                    (string-append
                                      "[scheme16 warning] REENTRANCY HAZARD: critical section in procedure '"
                                      caller-str
                                      "' calls yielding procedure '"
                                      (symbol->string yielding-sym)
                                      "' (call path: "
                                      (call-path->string path)
                                      ")"))))
                      (record-compiler-warning! msg)
                      (display-warning msg)))))))
        #t))))

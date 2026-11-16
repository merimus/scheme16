(define-library (codegen context)
  (export make-codegen-context
          make-new-codegen-context
          derive-lambda-codegen-context
          codegen-context?
          codegen-context-lambdas
          codegen-context-lambdas-set!
          codegen-context-lambdas-val
          codegen-context-clear-lambdas!
          codegen-context-stackmaps
          codegen-context-stackmaps-set!
          codegen-context-stackmaps-val
          codegen-context-frame-size
          codegen-context-frame-size-set!
          codegen-context-frame-size-val
          codegen-context-set-frame-size-val!
          codegen-context-closure-metadata
          codegen-context-closure-metadata-set!
          codegen-context-closure-metadata-val
          codegen-context-current-proc
          codegen-context-current-proc-set!
          codegen-context-asid-generator
          codegen-context-strings-list
          codegen-context-strings-list-set!
          codegen-context-strings-val
          codegen-context-intern-string!
          codegen-context-flonums-list
          codegen-context-flonums-list-set!
          codegen-context-flonums-val
          codegen-context-intern-flonum!
          codegen-context-symbols-list
          codegen-context-symbols-list-set!
          codegen-context-symbols-val
          codegen-context-globals-list
          codegen-context-globals-list-set!
          codegen-context-globals-val
          codegen-context-static-closures-list
          codegen-context-static-closures-list-set!
          codegen-context-static-closures-val
          codegen-context-allocation-sites
          codegen-context-allocation-sites-set!
          codegen-context-allocation-sites-val
          codegen-context-parent-cell
          codegen-context-parent-cell-set!
          codegen-context-set-parent-cell-val!
          codegen-context-files-list
          codegen-context-files-list-set!
          codegen-context-files-val
          codegen-context-module-info
          codegen-context-module-prefix-val
          codegen-context-set-module-prefix!
          codegen-context-imported-prefixes-val
          codegen-context-set-imported-prefixes!
          codegen-context-defined-globals-val
          codegen-context-set-defined-globals!
          codegen-context-separate-mode?
          codegen-context-freestanding?
          codegen-context-set-freestanding!
          codegen-context-freestanding-thread-getter
          codegen-context-set-freestanding-thread-getter!
          codegen-context-freestanding-gc-pending
          codegen-context-set-freestanding-gc-pending!
          codegen-context-freestanding-in-c-runtime
          codegen-context-set-freestanding-in-c-runtime!
          codegen-context-no-gc-check?
          codegen-context-set-no-gc-check?!
          codegen-context-no-simd?
          codegen-context-set-no-simd!
          codegen-context-raw-fn?
          codegen-context-set-raw-fn?!
          codegen-context-imported-raw-fns
          codegen-context-set-imported-raw-fns!
          codegen-context-static-buffers-val
          codegen-context-register-static-buffer!
          codegen-context-static-incbins-val
          codegen-context-register-static-incbin!
          codegen-context-c-wrappers-val
          codegen-context-register-c-wrapper!
          parse-freestanding-thread-getter
          get-allocation-site-id
          get-file-id)
  (import (scheme base)
          (scheme cxr)
          (scheme16 compat))
  (begin
    (define-record-type CodegenContext
      (make-codegen-context lambdas stackmaps frame-size closure-metadata current-proc asid-generator strings-list flonums-list symbols-list globals-list static-closures-list allocation-sites parent-cell files-list module-info)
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
      (parent-cell codegen-context-parent-cell codegen-context-parent-cell-set!)
      (files-list codegen-context-files-list codegen-context-files-list-set!)
      (module-info codegen-context-module-info codegen-context-module-info-set!))

    (define (string-starts-with? str prefix)
      (and (>= (string-length str) (string-length prefix))
           (string=? (substring str 0 (string-length prefix)) prefix)))

    (define (string-find-char str ch)
      (let ((len (string-length str)))
        (let loop ((i 0))
          (cond
            ((= i len) #f)
            ((char=? (string-ref str i) ch) i)
            (else (loop (+ i 1)))))))

    (define (parse-freestanding-thread-getter spec)
      (cond
        ((pair? spec) spec)
        ((not (string? spec)) '(sym "current_thread_descriptor"))
        ((or (string-starts-with? spec "func:") (string-starts-with? spec "call:"))
         (let ((colon (string-find-char spec #\:)))
           (list 'func (substring spec (+ colon 1) (string-length spec)))))
        ((string-starts-with? spec "msr:")
         (let* ((colon (string-find-char spec #\:))
                (val-str (substring spec (+ colon 1) (string-length spec)))
                (num (if (string-starts-with? val-str "0x")
                         (string->number (substring val-str 2 (string-length val-str)) 16)
                         (string->number val-str 10))))
           (list 'msr (or num val-str))))
        ((string-starts-with? spec "reg:")
         (let* ((colon (string-find-char spec #\:))
                (r (substring spec (+ colon 1) (string-length spec))))
           (list 'reg (string->symbol (if (string-starts-with? r "%") r (string-append "%" r))))))
        ((and (string-starts-with? spec "%r") (not (string-find-char spec #\:)))
         (list 'reg (string->symbol spec)))
        ((or (string=? spec "r12") (string=? spec "r13") (string=? spec "r14") (string=? spec "r15") (string=? spec "rbx"))
         (list 'reg (string->symbol (string-append "%" spec))))
        ((string-starts-with? spec "seg:")
         (parse-freestanding-thread-getter (substring spec 4 (string-length spec))))
        ((or (string-starts-with? spec "%gs:") (string-starts-with? spec "%fs:")
             (string-starts-with? spec "gs:") (string-starts-with? spec "fs:"))
         (let* ((colon (string-find-char spec #\:))
                (seg-raw (substring spec 0 colon))
                (seg (if (string-starts-with? seg-raw "%") seg-raw (string-append "%" seg-raw)))
                (off-str (substring spec (+ colon 1) (string-length spec)))
                (off (if (string-starts-with? off-str "0x")
                         (string->number (substring off-str 2 (string-length off-str)) 16)
                         (string->number off-str 10))))
           (list 'seg seg (or off 0))))
        ((string-starts-with? spec "sym:")
         (list 'sym (substring spec 4 (string-length spec))))
        (else
         (list 'sym spec))))

    (define (make-new-codegen-context initial-word-count opt-source-file)
      (let* ((asid-gen (let ((cnt 0)) (lambda (x) (set! cnt (+ cnt 1)) cnt)))
             (initial-files (if (and (string? opt-source-file) (not (string=? opt-source-file "")))
                                (list (cons opt-source-file 1))
                                '())))
        (make-codegen-context
          (list '())
          (list '())
          (list initial-word-count 0 0)
          (list '())
          (list 'g16_main)
          asid-gen
          (list '())
          (list '())
          (list '())
          (list '())
          (list '())
          (list '())
          (list #f)
          (list initial-files)
          (vector #f '() '() #f #f #f '() '() '() #f '() #f #f #f))))

    (define (derive-lambda-codegen-context ctx frame-size-box current-proc-val new-parent-cell)
      (make-codegen-context
        (codegen-context-lambdas ctx)
        (codegen-context-stackmaps ctx)
        frame-size-box
        (codegen-context-closure-metadata ctx)
        current-proc-val
        (codegen-context-asid-generator ctx)
        (codegen-context-strings-list ctx)
        (codegen-context-flonums-list ctx)
        (codegen-context-symbols-list ctx)
        (codegen-context-globals-list ctx)
        (codegen-context-static-closures-list ctx)
        (codegen-context-allocation-sites ctx)
        new-parent-cell
        (codegen-context-files-list ctx)
        (codegen-context-module-info ctx)))

    ;; Value-level getters & mutators
    (define (codegen-context-lambdas-val ctx) (car (codegen-context-lambdas ctx)))
    (define (codegen-context-clear-lambdas! ctx) (set-car! (codegen-context-lambdas ctx) '()))
    (define (codegen-context-stackmaps-val ctx) (car (codegen-context-stackmaps ctx)))
    (define (codegen-context-frame-size-val ctx) (car (codegen-context-frame-size ctx)))
    (define (codegen-context-set-frame-size-val! ctx val) (set-car! (codegen-context-frame-size ctx) val))
    (define (codegen-context-closure-metadata-val ctx) (car (codegen-context-closure-metadata ctx)))
    (define (codegen-context-strings-val ctx) (car (codegen-context-strings-list ctx)))
    (define (codegen-context-flonums-val ctx) (car (codegen-context-flonums-list ctx)))
    (define (codegen-context-symbols-val ctx) (car (codegen-context-symbols-list ctx)))
    (define (codegen-context-globals-val ctx) (car (codegen-context-globals-list ctx)))
    (define (codegen-context-static-closures-val ctx) (car (codegen-context-static-closures-list ctx)))
    (define (codegen-context-allocation-sites-val ctx) (car (codegen-context-allocation-sites ctx)))
    (define (codegen-context-set-parent-cell-val! ctx val) (set-car! (codegen-context-parent-cell ctx) val))
    (define (codegen-context-files-val ctx) (car (codegen-context-files-list ctx)))
    (define (codegen-context-module-prefix-val ctx) (vector-ref (codegen-context-module-info ctx) 0))
    (define (codegen-context-set-module-prefix! ctx val) (vector-set! (codegen-context-module-info ctx) 0 val))
    (define (codegen-context-imported-prefixes-val ctx) (vector-ref (codegen-context-module-info ctx) 1))
    (define (codegen-context-set-imported-prefixes! ctx val) (vector-set! (codegen-context-module-info ctx) 1 val))
    (define (codegen-context-defined-globals-val ctx) (vector-ref (codegen-context-module-info ctx) 2))
    (define (codegen-context-set-defined-globals! ctx val) (vector-set! (codegen-context-module-info ctx) 2 val))
    (define (codegen-context-freestanding? ctx)
      (if (> (vector-length (codegen-context-module-info ctx)) 3)
          (and (vector-ref (codegen-context-module-info ctx) 3) #t)
          #f))
    (define (codegen-context-set-freestanding! ctx val)
      (if (string? val)
          (begin
            (vector-set! (codegen-context-module-info ctx) 3 #t)
            (when (> (vector-length (codegen-context-module-info ctx)) 4)
              (vector-set! (codegen-context-module-info ctx) 4 (parse-freestanding-thread-getter val))))
          (begin
            (vector-set! (codegen-context-module-info ctx) 3 (and val #t))
            (when (and val (> (vector-length (codegen-context-module-info ctx)) 4)
                       (not (vector-ref (codegen-context-module-info ctx) 4)))
              (vector-set! (codegen-context-module-info ctx) 4 (parse-freestanding-thread-getter "current_thread_descriptor"))))))
    (define (codegen-context-freestanding-thread-getter ctx)
      (if (> (vector-length (codegen-context-module-info ctx)) 4)
          (vector-ref (codegen-context-module-info ctx) 4)
          #f))
    (define (codegen-context-set-freestanding-thread-getter! ctx val)
      (if (> (vector-length (codegen-context-module-info ctx)) 4)
          (vector-set! (codegen-context-module-info ctx) 4 (if (string? val) (parse-freestanding-thread-getter val) val))
          #f))
    (define (codegen-context-freestanding-gc-pending ctx)
      (if (> (vector-length (codegen-context-module-info ctx)) 11)
          (vector-ref (codegen-context-module-info ctx) 11)
          #f))
    (define (codegen-context-set-freestanding-gc-pending! ctx val)
      (if (> (vector-length (codegen-context-module-info ctx)) 11)
          (vector-set! (codegen-context-module-info ctx) 11 (if (string? val) (parse-freestanding-thread-getter val) val))
          #f))
    (define (codegen-context-freestanding-in-c-runtime ctx)
      (if (> (vector-length (codegen-context-module-info ctx)) 12)
          (vector-ref (codegen-context-module-info ctx) 12)
          #f))
    (define (codegen-context-set-freestanding-in-c-runtime! ctx val)
      (if (> (vector-length (codegen-context-module-info ctx)) 12)
          (vector-set! (codegen-context-module-info ctx) 12 (if (string? val) (parse-freestanding-thread-getter val) val))
          #f))
    (define (codegen-context-no-gc-check? ctx)
      (if (> (vector-length (codegen-context-module-info ctx)) 13)
          (and (vector-ref (codegen-context-module-info ctx) 13) #t)
          #f))
    (define (codegen-context-set-no-gc-check?! ctx val)
      (if (> (vector-length (codegen-context-module-info ctx)) 13)
          (vector-set! (codegen-context-module-info ctx) 13 (and val #t))
          #f))
    (define (codegen-context-no-simd? ctx)
      (if (> (vector-length (codegen-context-module-info ctx)) 5)
          (and (vector-ref (codegen-context-module-info ctx) 5) #t)
          #f))
    (define (codegen-context-set-no-simd! ctx val)
      (if (> (vector-length (codegen-context-module-info ctx)) 5)
          (vector-set! (codegen-context-module-info ctx) 5 (and val #t))
          #f))
    (define (codegen-context-raw-fn? ctx)
      (let ((mi (codegen-context-module-info ctx)))
        (if (> (vector-length mi) 9)
            (and (vector-ref mi 9) #t)
            #f)))
    (define (codegen-context-set-raw-fn?! ctx val)
      (let ((mi (codegen-context-module-info ctx)))
        (when (> (vector-length mi) 9)
          (vector-set! mi 9 (and val #t)))))
    (define (codegen-context-imported-raw-fns ctx)
      (let ((mi (codegen-context-module-info ctx)))
        (if (> (vector-length mi) 10)
            (vector-ref mi 10)
            '())))
    (define (codegen-context-set-imported-raw-fns! ctx val)
      (let ((mi (codegen-context-module-info ctx)))
        (when (> (vector-length mi) 10)
          (vector-set! mi 10 val))))
    (define (codegen-context-separate-mode? ctx)
      (or (and (codegen-context-module-prefix-val ctx) #t)
          (not (null? (codegen-context-imported-prefixes-val ctx)))))

    (define (codegen-context-static-buffers-val ctx)
      (let ((mi (codegen-context-module-info ctx)))
        (if (> (vector-length mi) 6)
            (reverse (vector-ref mi 6))
            '())))

    (define (codegen-context-register-static-buffer! ctx lbl size align section globl?)
      (let ((mi (codegen-context-module-info ctx)))
        (when (> (vector-length mi) 6)
          (let ((lst (vector-ref mi 6)))
            (letrec ((exists? (lambda (l)
                                (cond
                                  ((null? l) #f)
                                  ((string=? (caar l) lbl) #t)
                                  (else (exists? (cdr l)))))))
              (unless (exists? lst)
                (vector-set! mi 6 (cons (list lbl size align section globl?) lst))))))))

    (define (codegen-context-static-incbins-val ctx)
      (let ((mi (codegen-context-module-info ctx)))
        (if (> (vector-length mi) 7)
            (reverse (vector-ref mi 7))
            '())))

    (define (codegen-context-register-static-incbin! ctx start-lbl end-lbl path align)
      (let ((mi (codegen-context-module-info ctx)))
        (when (> (vector-length mi) 7)
          (let ((lst (vector-ref mi 7)))
            (letrec ((exists? (lambda (l)
                                (cond
                                  ((null? l) #f)
                                  ((string=? (caar l) start-lbl) #t)
                                  (else (exists? (cdr l)))))))
              (unless (exists? lst)
                (vector-set! mi 7 (cons (list start-lbl end-lbl path align) lst))))))))

    (define (codegen-context-c-wrappers-val ctx)
      (let ((mi (codegen-context-module-info ctx)))
        (if (> (vector-length mi) 8)
            (reverse (vector-ref mi 8))
            '())))

    (define (codegen-context-register-c-wrapper! ctx c-sym entry)
      (let ((mi (codegen-context-module-info ctx)))
        (when (> (vector-length mi) 8)
          (let ((lst (vector-ref mi 8)))
            (letrec ((exists? (lambda (l)
                                (cond
                                  ((null? l) #f)
                                  ((string=? (caar l) c-sym) #t)
                                  (else (exists? (cdr l)))))))
              (unless (exists? lst)
                (vector-set! mi 8 (cons (cons c-sym entry) lst))))))))

    (define (codegen-context-intern-string! ctx str)
      (let* ((box (codegen-context-strings-list ctx))
             (lst (car box)))
        (letrec ((loop (lambda (l)
                         (cond
                           ((null? l) #f)
                           ((string=? (caar l) str) (cadar l))
                           (else (loop (cdr l)))))))
          (let ((existing (loop lst)))
            (if existing
                existing
                (let ((new-lbl (gensym)))
                  (set-car! box (cons (list str new-lbl) lst))
                  new-lbl))))))

    (define (codegen-context-intern-flonum! ctx val)
      (let* ((box (codegen-context-flonums-list ctx))
             (lst (car box)))
        (letrec ((loop (lambda (l)
                         (cond
                           ((null? l) #f)
                           ((equal? (caar l) val) (cdar l))
                           (else (loop (cdr l)))))))
          (let ((existing (loop lst)))
            (if existing
                existing
                (let ((new-lbl (gensym)))
                  (set-car! box (cons (cons val new-lbl) lst))
                  new-lbl))))))

    (define (get-allocation-site-id type ctx)
      (let* ((curr (codegen-context-current-proc ctx))
             (proc-label (if (and (pair? curr) (symbol? (car curr)))
                             (car curr)
                             'scheme_entry))
             (sites-box (codegen-context-allocation-sites ctx)))
        (let ((sites (car sites-box)))
          (letrec ((loop (lambda (lst)
                           (cond
                             ((null? lst) #f)
                             ((and (eq? (cadar lst) proc-label)
                                   (eq? (cddar lst) type))
                              (caar lst))
                             (else (loop (cdr lst)))))))
            (let ((existing-id (loop sites)))
              (if existing-id
                  existing-id
                  (let ((new-id (+ (length sites) 1)))
                    (set-car! sites-box (cons (cons new-id (cons proc-label type)) sites))
                    new-id)))))))

    (define (get-file-id filename ctx)
      (let ((files-box (codegen-context-files-list ctx)))
        (let ((files (car files-box)))
          (letrec ((loop (lambda (lst)
                           (cond
                             ((null? lst) #f)
                             ((string=? (caar lst) filename) (cdar lst))
                             (else (loop (cdr lst)))))))
            (let ((existing-id (loop files)))
              (if existing-id
                  existing-id
                  (let ((new-id (+ (length files) 1)))
                    (set-car! files-box (cons (cons filename new-id) files))
                    new-id)))))))
  ))

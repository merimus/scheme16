;; Ported SRFI-64 Testing Framework for Scheme16
;; Based on standard Per Bothner reference implementation and Chibi adaptation.

(define %test-runner-cookie (list "test-runner"))

;; Implement test-runner as a standard vector for max performance and compatibility
(define (test-runner? obj)
  (and (vector? obj)
       (> (vector-length obj) 1)
       (eq? (vector-ref obj 0) %test-runner-cookie)))

(define (%test-runner-alloc)
  (let ((runner (make-vector 23 #f)))
    (vector-set! runner 0 %test-runner-cookie)
    runner))

;; Vector accessors and mutators
(define (test-runner-pass-count runner) (vector-ref runner 1))
(define (test-runner-pass-count! runner value) (vector-set! runner 1 value))

(define (test-runner-fail-count runner) (vector-ref runner 2))
(define (test-runner-fail-count! runner value) (vector-set! runner 2 value))

(define (test-runner-xpass-count runner) (vector-ref runner 3))
(define (test-runner-xpass-count! runner value) (vector-set! runner 3 value))

(define (test-runner-xfail-count runner) (vector-ref runner 4))
(define (test-runner-xfail-count! runner value) (vector-set! runner 4 value))

(define (test-runner-skip-count runner) (vector-ref runner 5))
(define (test-runner-skip-count! runner value) (vector-set! runner 5 value))

(define (%test-runner-skip-list runner) (vector-ref runner 6))
(define (%test-runner-skip-list! runner value) (vector-set! runner 6 value))

(define (%test-runner-fail-list runner) (vector-ref runner 7))
(define (%test-runner-fail-list! runner value) (vector-set! runner 7 value))

(define (%test-runner-run-list runner) (vector-ref runner 8))
(define (%test-runner-run-list! runner value) (vector-set! runner 8 value))

(define (%test-runner-skip-save runner) (vector-ref runner 9))
(define (%test-runner-skip-save! runner value) (vector-set! runner 9 value))

(define (%test-runner-fail-save runner) (vector-ref runner 10))
(define (%test-runner-fail-save! runner value) (vector-set! runner 10 value))

(define (test-runner-group-stack runner) (vector-ref runner 11))
(define (test-runner-group-stack! runner value) (vector-set! runner 11 value))

(define (test-runner-on-test-begin runner) (vector-ref runner 12))
(define (test-runner-on-test-begin! runner value) (vector-set! runner 12 value))

(define (test-runner-on-test-end runner) (vector-ref runner 13))
(define (test-runner-on-test-end! runner value) (vector-set! runner 13 value))

(define (test-runner-on-group-begin runner) (vector-ref runner 14))
(define (test-runner-on-group-begin! runner value) (vector-set! runner 14 value))

(define (test-runner-on-group-end runner) (vector-ref runner 15))
(define (test-runner-on-group-end! runner value) (vector-set! runner 15 value))

(define (test-runner-on-final runner) (vector-ref runner 16))
(define (test-runner-on-final! runner value) (vector-set! runner 16 value))

(define (test-runner-on-bad-count runner) (vector-ref runner 17))
(define (test-runner-on-bad-count! runner value) (vector-set! runner 17 value))

(define (test-runner-on-bad-end-name runner) (vector-ref runner 18))
(define (test-runner-on-bad-end-name! runner value) (vector-set! runner 18 value))

(define (%test-runner-total-count runner) (vector-ref runner 19))
(define (%test-runner-total-count! runner value) (vector-set! runner 19 value))

(define (%test-runner-count-list runner) (vector-ref runner 20))
(define (%test-runner-count-list! runner value) (vector-set! runner 20 value))

(define (test-result-alist runner) (vector-ref runner 21))
(define (test-result-alist! runner value) (vector-set! runner 21 value))

(define (test-runner-aux-value runner) (vector-ref runner 22))
(define (test-runner-aux-value! runner value) (vector-set! runner 22 value))


(define (test-runner-reset runner)
  (test-result-alist! runner '())
  (test-runner-pass-count! runner 0)
  (test-runner-fail-count! runner 0)
  (test-runner-xpass-count! runner 0)
  (test-runner-xfail-count! runner 0)
  (test-runner-skip-count! runner 0)
  (%test-runner-total-count! runner 0)
  (%test-runner-count-list! runner '())
  (%test-runner-run-list! runner #t)
  (%test-runner-skip-list! runner '())
  (%test-runner-fail-list! runner '())
  (%test-runner-skip-save! runner '())
  (%test-runner-fail-save! runner '())
  (test-runner-group-stack! runner '()))

(define (test-runner-group-path runner)
  (reverse (test-runner-group-stack runner)))

(define (%test-null-callback runner) #f)

(define (test-runner-null)
  (let ((runner (%test-runner-alloc)))
    (test-runner-reset runner)
    (test-runner-on-group-begin! runner (lambda (runner name count) #f))
    (test-runner-on-group-end! runner %test-null-callback)
    (test-runner-on-final! runner %test-null-callback)
    (test-runner-on-test-begin! runner %test-null-callback)
    (test-runner-on-test-end! runner %test-null-callback)
    (test-runner-on-bad-count! runner (lambda (runner count expected) #f))
    (test-runner-on-bad-end-name! runner (lambda (runner begin end) #f))
    runner))

;; Disable log file output by default for embedded execution
(define test-log-to-file #f)

(define (test-runner-simple)
  (let ((runner (%test-runner-alloc)))
    (test-runner-reset runner)
    (test-runner-on-group-begin! runner test-on-group-begin-simple)
    (test-runner-on-group-end! runner test-on-group-end-simple)
    (test-runner-on-final! runner test-on-final-simple)
    (test-runner-on-test-begin! runner test-on-test-begin-simple)
    (test-runner-on-test-end! runner test-on-test-end-simple)
    (test-runner-on-bad-count! runner test-on-bad-count-simple)
    (test-runner-on-bad-end-name! runner test-on-bad-end-name-simple)
    runner))

(define %test-runner-current (make-vector 1 #f))
(define-syntax test-runner-current
  (syntax-rules ()
    ((test-runner-current)
     (vector-ref %test-runner-current 0))
    ((test-runner-current runner)
     (vector-set! %test-runner-current 0 runner))))

(define %test-runner-factory (make-vector 1 test-runner-simple))
(define-syntax test-runner-factory
  (syntax-rules ()
    ((test-runner-factory)
     (vector-ref %test-runner-factory 0))
    ((test-runner-factory runner)
     (vector-set! %test-runner-factory 0 runner))))

(define (test-runner-get)
  (let ((r (test-runner-current)))
    (if (not r)
        (error 'srfi-64 "test-runner not initialized - test-begin missing?")
        #f)
    r))

(define (%test-specifier-matches spec runner)
  (spec runner))

(define (test-runner-create)
  ((test-runner-factory)))

(define (%test-any-specifier-matches list runner)
  (let loop ((l list))
    (cond ((null? l) #f)
	  ((%test-specifier-matches (car l) runner) #t)
	  (else (loop (cdr l))))))

(define (%test-should-execute runner)
  (let ((run (%test-runner-run-list runner)))
    (cond ((or
	    (not (or (eqv? run #t)
		     (%test-any-specifier-matches run runner)))
	    (%test-any-specifier-matches
	     (%test-runner-skip-list runner)
	     runner))
	    (test-result-set! runner 'result-kind 'skip)
	    #f)
	  ((%test-any-specifier-matches
	    (%test-runner-fail-list runner)
	    runner)
	   (test-result-set! runner 'result-kind 'xfail)
	   'xfail)
	  (else #t))))

(define (%test-begin suite-name count)
  (if (not (test-runner-current))
      (let ((r (test-runner-create)))
	(test-runner-current r)
	(test-runner-on-final! r
	  (let ((old-final (test-runner-on-final r)))
	    (lambda (r) (old-final r) (test-runner-current #f)))))
      #f)
  (let ((runner (test-runner-current)))
    ((test-runner-on-group-begin runner) runner suite-name count)
    (%test-runner-skip-save! runner
			       (cons (%test-runner-skip-list runner)
				     (%test-runner-skip-save runner)))
    (%test-runner-fail-save! runner
			       (cons (%test-runner-fail-list runner)
				     (%test-runner-fail-save runner)))
    (%test-runner-count-list! runner
			     (cons (cons (%test-runner-total-count runner)
					 count)
				   (%test-runner-count-list runner)))
    (test-runner-group-stack! runner (cons suite-name
					(test-runner-group-stack runner)))))

(define-syntax test-begin
  (syntax-rules ()
    ((test-begin suite-name)
     (%test-begin suite-name #f))
    ((test-begin suite-name count)
     (%test-begin suite-name count))))

(define (test-on-group-begin-simple runner suite-name count)
  (if (null? (test-runner-group-stack runner))
      (begin
	(display "%%%% Starting test ")
	(display suite-name)
	(newline))
      #f)
  #f)

(define (test-on-group-end-simple runner)
  #f)

(define (%test-on-bad-count-write runner count expected-count port)
  (display "*** Total number of tests was " port)
  (display count port)
  (display " but should be " port)
  (display expected-count port)
  (display ". ***" port)
  (newline port))

(define (test-on-bad-count-simple runner count expected-count)
  (%test-on-bad-count-write runner count expected-count (current-output-port)))

(define (test-on-bad-end-name-simple runner begin-name end-name)
  (let ((msg (string-append "test-end " (string-append begin-name (string-append " does not match test-begin " end-name)))))
    (error 'srfi-64 msg)))

(define (%test-final-report1 value label port)
  (if (> value 0)
      (begin
	(display label port)
	(display value port)
	(newline port))
      #f))

(define (%test-final-report-simple runner port)
  (%test-final-report1 (test-runner-pass-count runner)
		      "# of expected passes      " port)
  (%test-final-report1 (test-runner-xfail-count runner)
		      "# of expected failures    " port)
  (%test-final-report1 (test-runner-xpass-count runner)
		      "# of unexpected successes " port)
  (%test-final-report1 (test-runner-fail-count runner)
		      "# of unexpected failures  " port)
  (%test-final-report1 (test-runner-skip-count runner)
		      "# of skipped tests        " port))

(define (test-on-final-simple runner)
  (%test-final-report-simple runner (current-output-port)))

(define (%test-format-line runner)
  "")

(define (%test-end suite-name line-info)
  (let* ((r (test-runner-get))
	 (groups (test-runner-group-stack r)))
    (test-result-alist! r line-info)
    (if (null? groups)
	(error 'srfi-64 "test-end not in a group")
	#f)
    (if (and suite-name (not (equal? suite-name (car groups))))
	((test-runner-on-bad-end-name r) r suite-name (car groups))
	#f)
    (let* ((count-list (%test-runner-count-list r))
	   (expected-count (cdr (car count-list)))
	   (saved-count (car (car count-list)))
	   (group-count (- (%test-runner-total-count r) saved-count)))
      (if (and expected-count
	       (not (= expected-count group-count)))
	  ((test-runner-on-bad-count r) r group-count expected-count)
	  #f)
      ((test-runner-on-group-end r) r)
      (test-runner-group-stack! r (cdr (test-runner-group-stack r)))
      (%test-runner-skip-list! r (car (%test-runner-skip-save r)))
      (%test-runner-skip-save! r (cdr (%test-runner-skip-save r)))
      (%test-runner-fail-list! r (car (%test-runner-fail-save r)))
      (%test-runner-fail-save! r (cdr (%test-runner-fail-save r)))
      (%test-runner-count-list! r (cdr count-list))
      (if (null? (test-runner-group-stack r))
	  ((test-runner-on-final r) r)
	  #f))))

(define-syntax test-group
  (syntax-rules ()
    ((test-group suite-name body ...)
     (let ((r (or (test-runner-current)
                  (begin
                   (test-runner-current (test-runner-create))
                   (test-runner-current)))))
       (test-result-alist! r (list (cons 'test-name suite-name)))
       (if (%test-should-execute r)
	   (begin
	     (test-begin suite-name)
	     body ...
	     (test-end suite-name))
	   #f)))))

(define (test-on-test-begin-simple runner)
  #f)

(define-syntax test-result-ref
  (syntax-rules ()
    ((test-result-ref runner pname)
     (test-result-ref runner pname #f))
    ((test-result-ref runner pname default)
     (let ((p (assq pname (test-result-alist runner))))
       (if p (cdr p) default)))))

(define (test-on-test-end-simple runner)
  (let ((kind (test-result-ref runner 'result-kind)))
    (if (memq kind '(fail xpass))
	(let* ((results (test-result-alist runner))
	       (test-name (assq 'test-name results))
               (expected (test-result-ref runner 'expected-value))
               (actual (test-result-ref runner 'actual-value)))
	  (display (if (eq? kind 'xpass) "XPASS" "FAIL"))
	  (if test-name
	      (begin
		(display " ")
		(display (cdr test-name)))
	      #f)
          (display " | Expected: ")
          (write expected)
          (display " | Got: ")
          (write actual)
	  (newline))
	#f)))

(define (test-result-set! runner pname value)
  (let* ((alist (test-result-alist runner))
	 (p (assq pname alist)))
    (if p
	(set-cdr! p value)
	(test-result-alist! runner (cons (cons pname value) alist)))))

(define (test-result-actual-value! runner value)
  (test-result-set! runner 'actual-value value))

(define (test-result-expected-value! runner value)
  (test-result-set! runner 'expected-value value))

(define (test-result-clear runner)
  (test-result-alist! runner '()))

(define (test-result-kind runner)
  (test-result-ref runner 'result-kind))

(define (test-passed? runner)
  (memq (test-result-ref runner 'result-kind) '(pass xpass)))

(define (%test-report-result)
  (let* ((r (test-runner-get))
	 (result-kind (test-result-kind r)))
    (case result-kind
      ((pass)
       (test-runner-pass-count! r (+ 1 (test-runner-pass-count r))))
      ((fail)
       (test-runner-fail-count!	r (+ 1 (test-runner-fail-count r))))
      ((xpass)
       (test-runner-xpass-count! r (+ 1 (test-runner-xpass-count r))))
      ((xfail)
       (test-runner-xfail-count! r (+ 1 (test-runner-xfail-count r))))
      (else
       (test-runner-skip-count! r (+ 1 (test-runner-skip-count r)))))
    (%test-runner-total-count! r (+ 1 (%test-runner-total-count r)))
    ((test-runner-on-test-end r) r)))

(define-syntax %test-evaluate-with-catch
  (syntax-rules ()
    ((%test-evaluate-with-catch test-expression)
     (guard (err (else #f)) test-expression))))

(define (%test-on-test-begin r)
  (%test-should-execute r)
  ((test-runner-on-test-begin r) r)
  (not (eq? 'skip (test-result-ref r 'result-kind))))

(define (%test-on-test-end r result)
  (test-result-set! r 'result-kind
		    (if (eq? (test-result-ref r 'result-kind) 'xfail)
			(if result 'xpass 'xfail)
			(if result 'pass 'fail))))

(define (test-runner-test-name runner)
  (test-result-ref runner 'test-name ""))

(define-syntax %test-comp2body
  (syntax-rules ()
    ((%test-comp2body r comp expected expr)
     (let ()
       (if (%test-on-test-begin r)
	   (let ((exp expected))
	     (test-result-expected-value! r exp)
	     (let ((res (%test-evaluate-with-catch expr)))
	       (test-result-actual-value! r res)
	       (%test-on-test-end r (comp exp res))))
	   #f)
       (%test-report-result)))))

(define-syntax %test-comp1body
  (syntax-rules ()
    ((%test-comp1body r expr)
     (let ()
       (if (%test-on-test-begin r)
	   (let ()
	     (let ((res (%test-evaluate-with-catch expr)))
	       (test-result-actual-value! r res)
	       (%test-on-test-end r res)))
	   #f)
       (%test-report-result)))))

(define-syntax test-end
  (syntax-rules ()
    ((test-end)
     (%test-end #f '()))
    ((test-end suite-name)
     (%test-end suite-name '()))))

(define-syntax test-assert
  (syntax-rules ()
    ((test-assert tname test-expression)
     (let* ((r (test-runner-get)))
       (test-result-alist! r (list (cons 'test-name tname)))
       (%test-comp1body r test-expression)))
    ((test-assert test-expression)
     (let* ((r (test-runner-get)))
       (test-result-alist! r '())
       (%test-comp1body r test-expression)))))

(define-syntax %test-comp2
  (syntax-rules ()
    ((%test-comp2 comp tname expected expr)
     (let* ((r (test-runner-get)))
       (test-result-alist! r (list (cons 'test-name tname)))
       (%test-comp2body r comp expected expr)))
    ((%test-comp2 comp expected expr)
     (let* ((r (test-runner-get)))
       (test-result-alist! r '())
       (%test-comp2body r comp expected expr)))))

(define-syntax test-equal
  (syntax-rules ()
    ((test-equal . rest)
     (%test-comp2 equal? . rest))))

(define-syntax test-eqv
  (syntax-rules ()
    ((test-eqv . rest)
     (%test-comp2 eqv? . rest))))

(define-syntax test-eq
  (syntax-rules ()
    ((test-eq . rest)
     (%test-comp2 eq? . rest))))

(define-syntax %test-error
  (syntax-rules ()
    ((%test-error r etype expr)
     (%test-comp1body r (guard (ex (else #t)) expr #f)))))

(define-syntax test-error
  (syntax-rules ()
    ((test-error name etype expr)
     (let ((r (test-runner-get)))
       (test-result-alist! r `((test-name . ,name)))
       (%test-error r etype expr)))
    ((test-error etype expr)
     (let ((r (test-runner-get)))
       (test-result-alist! r '())
       (%test-error r etype expr)))
    ((test-error expr)
     (let ((r (test-runner-get)))
       (test-result-alist! r '())
       (%test-error r #t expr)))))

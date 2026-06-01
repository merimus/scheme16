;; Standard helper definitions
(define (not x) (if x #f #t))

(define (eqv? x y)
  (if (eq? x y)
      #t
      (if (flonum? x)
          (if (flonum? y)
              (fl= x y)
              #f)
          #f)))

(define (list? x)
  (letrec ((loop (lambda (curr)
                   (if (null? curr)
                       #t
                       (if (pair? curr)
                           (loop (cdr curr))
                           #f)))))
    (loop x)))

(define (string=? s1 s2)
  (let ((len1 (string-length s1))
        (len2 (string-length s2)))
    (if (= len1 len2)
        (letrec ((loop (lambda (i)
                         (if (= i len1)
                             #t
                             (if (eq? (string-ref s1 i) (string-ref s2 i))
                                 (loop (+ i 1))
                                 #f)))))
          (loop 0))
        #f)))

(define (equal? x y)
  (if (pair? x)
      (if (pair? y)
          (if (equal? (car x) (car y))
              (equal? (cdr x) (cdr y))
              #f)
          #f)
      (if (string? x)
          (if (string? y)
              (string=? x y)
              #f)
          (eqv? x y))))

;; List Utilities
(define (map proc lst)
  (if (null? lst)
      '()
      (cons (proc (car lst)) (map proc (cdr lst)))))

(define (for-each proc lst)
  (if (null? lst)
      #t
      (let ((_ (proc (car lst))))
        (for-each proc (cdr lst)))))

(define (length lst)
  (letrec ((len (lambda (l acc)
                  (if (null? l)
                      acc
                      (len (cdr l) (+ acc 1))))))
    (len lst 0)))

(define (reverse lst)
  (letrec ((rev (lambda (l acc)
                  (if (null? l)
                      acc
                      (rev (cdr l) (cons (car l) acc))))))
    (rev lst '())))

(define (cadr x) (car (cdr x)))
(define (cddr x) (cdr (cdr x)))
(define (caddr x) (car (cdr (cdr x))))
(define (cdddr x) (cdr (cdr (cdr x))))
(define (cadddr x) (car (cdr (cdr (cdr x)))))

(define (append lst1 lst2)
  (if (null? lst1)
      lst2
      (cons (car lst1) (append (cdr lst1) lst2))))

(define (member x lst)
  (if (null? lst)
      #f
      (if (equal? x (car lst))
          lst
          (member x (cdr lst)))))

(define (memq x lst)
  (if (null? lst)
      #f
      (if (eq? x (car lst))
          lst
          (memq x (cdr lst)))))

(define (memv x lst)
  (if (null? lst)
      #f
      (if (eqv? x (car lst))
          lst
          (memv x (cdr lst)))))

(define (assoc x alist)
  (if (null? alist)
      #f
      (let ((entry (car alist)))
        (if (equal? x (car entry))
            entry
            (assoc x (cdr alist))))))

(define (assq x alist)
  (if (null? alist)
      #f
      (let ((entry (car alist)))
        (if (eq? x (car entry))
            entry
            (assq x (cdr alist))))))

(define (assv x alist)
  (if (null? alist)
      #f
      (let ((entry (car alist)))
        (if (eqv? x (car entry))
            entry
            (assv x (cdr alist))))))

(define (list-ref lst n)
  (if (= n 0)
      (car lst)
      (list-ref (cdr lst) (- n 1))))

(define (list-tail lst n)
  (if (= n 0)
      lst
      (list-tail (cdr lst) (- n 1))))

;; Arithmetic Predicates & Helpers
(define (zero? x) (= x 0))
(define (positive? x) (> x 0))
(define (negative? x) (< x 0))

(define (abs x)
  (if (< x 0)
      (- 0 x)
      x))

(define (even? n)
  (letrec ((check (lambda (x)
                    (if (= x 0)
                        #t
                        (if (= x 1)
                            #f
                            (check (- x 2)))))))
    (check (abs n))))

(define (odd? n) (not (even? n)))

(define (max x y)
  (if (> x y) x y))

(define (min x y)
  (if (< x y) x y))

;; Standard Macros (standard templates)

(define-syntax list
  (syntax-rules ()
    ((list) '())
    ((list x y ...) (cons x (list y ...)))))

(define-syntax and
  (syntax-rules ()
    ((and) #t)
    ((and x) x)
    ((and x y ...) (if x (and y ...) #f))))

(define-syntax or
  (syntax-rules ()
    ((or) #f)
    ((or x) x)
    ((or x y ...) (let ((val x)) (if val val (or y ...))))))

(define-syntax when
  (syntax-rules ()
    ((when test body ...)
     (if test (begin body ...) (void)))))

(define-syntax unless
  (syntax-rules ()
    ((unless test body ...)
     (if test (void) (begin body ...)))))

(define-syntax cond
  (syntax-rules (else)
    ((cond (else result1 result2 ...))
     (begin result1 result2 ...))
    ((cond (test result1 result2 ...))
     (if test (begin result1 result2 ...) (void)))
    ((cond (test result1 result2 ...) clause1 clause2 ...)
     (if test
         (begin result1 result2 ...)
         (cond clause1 clause2 ...)))))

(define-syntax case
  (syntax-rules (else)
    ((case key (else result1 result2 ...))
     (begin result1 result2 ...))
    ((case key ((atoms ...) result1 result2 ...))
     (if (member key '(atoms ...))
         (begin result1 result2 ...)
         (void)))
    ((case key ((atoms ...) result1 result2 ...) clause1 clause2 ...)
     (if (member key '(atoms ...))
         (begin result1 result2 ...)
         (case key clause1 clause2 ...)))
    ((case key-expr clause1 clause2 ...)
     (let ((atom-key key-expr))
       (case atom-key clause1 clause2 ...)))))

(define-syntax do
  (syntax-rules ()
    ((do bindings test-and-exprs command ...)
     (%do-helper () () () bindings test-and-exprs (command ...)))))

(define-syntax %do-helper
  (syntax-rules ()
    ((%do-helper (v-acc ...) (i-acc ...) (s-acc ...)
                 ((v i s) rest ...)
                 test-and-exprs
                 commands)
     (%do-helper (v-acc ... v) (i-acc ... i) (s-acc ... s)
                 (rest ...)
                 test-and-exprs
                 commands))
    ((%do-helper (v-acc ...) (i-acc ...) (s-acc ...)
                 ((v i) rest ...)
                 test-and-exprs
                 commands)
     (%do-helper (v-acc ... v) (i-acc ... i) (s-acc ... v)
                 (rest ...)
                 test-and-exprs
                 commands))
    ((%do-helper (v ...) (i ...) (s ...)
                 ()
                 (test expr ...)
                 (command ...))
     (letrec ((loop (lambda (v ...)
                      (if test
                          (begin #f expr ...)
                          (begin
                            command ...
                            (loop s ...))))))
       (loop i ...)))))

(define (<= x y) (or (< x y) (= x y)))
(define (>= x y) (or (> x y) (= x y)))

(define (write x) (display x))
(define (newline) (write-char-int 10 (current-output-port)))

;; List-Vector utilities
(define (vector->list vec)
  (let ((len (vector-length vec)))
    (letrec ((loop (lambda (i acc)
                     (if (< i 0)
                         acc
                         (loop (- i 1) (cons (vector-ref vec i) acc))))))
      (loop (- len 1) '()))))

(define (list->vector lst)
  (let* ((len (length lst))
         (vec (make-vector len #f)))
    (letrec ((loop (lambda (i curr)
                     (if (null? curr)
                         vec
                         (begin
                           (vector-set! vec i (car curr))
                           (loop (+ i 1) (cdr curr)))))))
      (loop 0 lst))))

(define (vector-fill! vec fill)
  (let ((len (vector-length vec)))
    (letrec ((loop (lambda (i)
                     (if (= i len)
                         vec
                         (begin
                           (vector-set! vec i fill)
                           (loop (+ i 1)))))))
      (loop 0))))

(define (vector-copy vec)
  (let* ((len (vector-length vec))
         (new-vec (make-vector len #f)))
    (letrec ((loop (lambda (i)
                     (if (= i len)
                         new-vec
                         (begin
                           (vector-set! new-vec i (vector-ref vec i))
                           (loop (+ i 1)))))))
      (loop 0))))

;; List-String utilities
(define (string->list str)
  (let ((len (string-length str)))
    (letrec ((loop (lambda (i acc)
                     (if (< i 0)
                         acc
                         (loop (- i 1) (cons (string-ref str i) acc))))))
      (loop (- len 1) '()))))

(define (list->string lst)
  (if (null? lst)
      ""
      (string-append (code->string (car lst)) (list->string (cdr lst)))))

(define (string-copy str)
  (string-append str ""))

;; ASCII Character operations
(define (char? x) (and (integer? x) (>= x 0) (<= x 127)))

(define (char=? x y) (= x y))
(define (char<? x y) (< x y))
(define (char>? x y) (> x y))
(define (char<=? x y) (<= x y))
(define (char>=? x y) (>= x y))

(define (char-alphabetic? c)
  (or (and (>= c 65) (<= c 90))
      (and (>= c 97) (<= c 122))))

(define (char-numeric? c)
  (and (>= c 48) (<= c 57)))

(define (char-whitespace? c)
  (or (= c 32)  ; space
      (= c 9)   ; tab
      (= c 10)  ; newline
      (= c 13)  ; carriage return
      (= c 12))) ; page

(define (char-upper-case? c)
  (and (>= c 65) (<= c 90)))

(define (char-lower-case? c)
  (and (>= c 97) (<= c 122)))

(define (char-upcase c)
  (if (and (>= c 97) (<= c 122))
      (- c 32)
      c))

(define (char-downcase c)
  (if (and (>= c 65) (<= c 90))
      (+ c 32)
      c))

(define (char-ci=? x y) (= (char-downcase x) (char-downcase y)))
(define (char-ci<? x y) (< (char-downcase x) (char-downcase y)))
(define (char-ci>? x y) (> (char-downcase x) (char-downcase y)))
(define (char-ci<=? x y) (<= (char-downcase x) (char-downcase y)))
(define (char-ci>=? x y) (>= (char-downcase x) (char-downcase y)))

;; Lazy promises
(define (promise? x)
  (and (pair? x) (eq? (car x) 'promise)))

(define (make-promise forced? thunk-or-val)
  (cons 'promise (cons forced? thunk-or-val)))

(define (force p)
  (if (not (promise? p))
      p
      (let ((forced? (car (cdr p)))
            (thunk-or-val (cdr (cdr p))))
        (if forced?
            thunk-or-val
            (let ((val (thunk-or-val)))
              (set-car! (cdr p) #t)
              (set-cdr! (cdr p) val)
              val)))))

;; Error objects
(define (error-object? x)
  (and (pair? x) (eq? (car x) 'error-object)))

(define (make-error-object message irritants)
  (cons 'error-object (cons message irritants)))

(define (error-object-message x)
  (if (error-object? x)
      (car (cdr x))
      (error 'error-object-message_type_mismatch x)))

(define (error-object-irritants x)
  (if (error-object? x)
      (cdr (cdr x))
      (error 'error-object-irritants_type_mismatch x)))

(define (call-with-values producer consumer)
  (let ((res (producer)))
    (if (and (pair? res) (eq? (car res) 'values-tuple))
        (let ((vals (cdr res)))
          (let ((len (length vals)))
            (cond
             ((= len 0) (consumer))
             ((= len 1) (consumer (car vals)))
             ((= len 2) (consumer (car vals) (cadr vals)))
             ((= len 3) (consumer (car vals) (cadr vals) (caddr vals)))
             ((= len 4) (consumer (car vals) (cadr vals) (caddr vals) (cadddr vals)))
             (else (error 'call-with-values_too_many_values vals)))))
        (consumer res))))

(define *active-wind-handlers* '())

(define (dynamic-wind before thunk after)
  (before)
  (set! *active-wind-handlers* (cons (cons before after) *active-wind-handlers*))
  (let ((res (thunk)))
    (set! *active-wind-handlers* (cdr *active-wind-handlers*))
    (after)
    res))

(define %primitive-call/cc %primitive-call/cc)

(define (call/cc receiver)
  (let ((captured-winds *active-wind-handlers*))
    (%primitive-call/cc
      (lambda (k)
        (receiver
          (lambda (val)
            (letrec ((rewind (lambda (current target)
                               (cond
                                 ((eq? current target) #f)
                                 ((null? current)
                                  (rewind '() (cdr target))
                                  ((car (car target))))
                                 ((memq (car current) target)
                                  (rewind current (cdr target))
                                  ((car (car target))))
                                 (else
                                  ((cdr (car current)))
                                  (rewind (cdr current) target))))))
              (rewind *active-wind-handlers* captured-winds)
              (set! *active-wind-handlers* captured-winds)
              (k val))))))))

(define call-with-current-continuation call/cc)

(define (make-parameter init . opt)
  (let ((converter (if (null? opt) (lambda (x) x) (car opt))))
    (let ((cell (cons (converter init) '())))
      (lambda val
        (if (null? val)
            (car cell)
            (let ((new-val (converter (car val))))
              (set-car! cell new-val)
              new-val))))))

;; Ported SRFI-69 Hash Table Library for Scheme16

(define-record-type hash-table
  (%make-hash-table buckets size equiv hash-fn)
  hash-table?
  (buckets %hash-table-buckets %set-hash-table-buckets!)
  (size %hash-table-size %set-hash-table-size!)
  (equiv %hash-table-equiv)
  (hash-fn %hash-table-hash-fn))

(define (string-hash str . opt-bound)
  (let ((len (string-length str))
        (bound (if (null? opt-bound) 536870911 (car opt-bound))))
    (letrec ((loop (lambda (i h)
                     (if (= i len)
                         h
                         (loop (+ i 1)
                               (modulo (+ (* h 33) (char->integer (string-ref str i))) bound))))))
      (loop 0 5381))))

(define (string-ci-hash str . opt-bound)
  (let ((len (string-length str))
        (bound (if (null? opt-bound) 536870911 (car opt-bound))))
    (letrec ((loop (lambda (i h)
                     (if (= i len)
                         h
                         (let* ((code (char->integer (string-ref str i)))
                                (lower-code (if (and (>= code 65) (<= code 90)) (+ code 32) code)))
                           (loop (+ i 1)
                                 (modulo (+ (* h 33) lower-code) bound)))))))
      (loop 0 5381))))

(define (fast-symbol-hash sym bound)
  (modulo (abs (%symbol-hash sym)) bound))

(define (shallow-hash obj depth)
  (cond
    ((symbol? obj) (modulo (abs (%symbol-hash obj)) 16777215))
    ((exact-integer? obj) (modulo (abs obj) 16777215))
    ((char? obj) (char->integer obj))
    ((boolean? obj) (if obj 1 2))
    ((null? obj) 0)
    ((string? obj) (string-hash obj 16777215))
    ((pair? obj)
     (if (<= depth 0)
         19
         (modulo (+ (* (shallow-hash (car obj) (- depth 1)) 33)
                    (shallow-hash (cdr obj) (- depth 1)))
                 16777215)))
    (else 42)))

(define (hash obj . opt-bound)
  (let ((bound (if (null? opt-bound) 536870911 (car opt-bound))))
    (cond
      ((symbol? obj) (fast-symbol-hash obj bound))
      ((exact-integer? obj) (modulo (abs obj) bound))
      ((string? obj) (string-hash obj bound))
      ((char? obj) (modulo (char->integer obj) bound))
      ((boolean? obj) (modulo (if obj 1 2) bound))
      ((null? obj) 0)
      ((pair? obj) (modulo (shallow-hash obj 4) bound))
      ((vector? obj) (let ((len (vector-length obj)))
                       (if (= len 0)
                           0
                           (modulo (+ len (shallow-hash (vector-ref obj 0) 2)) bound))))
      ((real? obj)
       (if (and (= obj obj) (> obj -1000000000.0) (< obj 1000000000.0))
           (modulo (exact (floor (abs obj))) bound)
           (modulo 17 bound)))
      (else (modulo 42 bound)))))

(define (hash-by-identity obj . opt-bound)
  (let ((bound (if (null? opt-bound) 536870911 (car opt-bound))))
    (cond
      ((symbol? obj) (fast-symbol-hash obj bound))
      ((exact-integer? obj) (modulo (abs obj) bound))
      ((pair? obj) (modulo (shallow-hash obj 4) bound))
      (else (hash obj bound)))))

(define (make-hash-table . opt)
  (let* ((raw-equiv (if (null? opt) equal? (car opt)))
         (equiv (cond
                  ((or (eq? raw-equiv 'eq?) (eq? raw-equiv eq?)) eq?)
                  ((or (eq? raw-equiv 'eqv?) (eq? raw-equiv eqv?)) eqv?)
                  ((or (eq? raw-equiv 'equal?) (eq? raw-equiv equal?)) equal?)
                  (else raw-equiv)))
         (default-hash (cond
                        ((eq? equiv eq?) hash-by-identity)
                        ((eq? equiv eqv?) hash-by-identity)
                        (else hash)))
         (hash-fn (if (or (null? opt) (null? (cdr opt))) default-hash (cadr opt)))
         (capacity (if (or (null? opt) (null? (cdr opt)) (null? (cddr opt))) 64 (caddr opt))))
    (%make-hash-table (make-vector capacity '()) 0 equiv hash-fn)))

(define (hash-table-equivalence-function ht) (%hash-table-equiv ht))
(define (hash-table-hash-function ht) (%hash-table-hash-fn ht))

(define (hash-table-ref ht key . opt-thunk)
  (let* ((buckets (%hash-table-buckets ht))
         (capacity (vector-length buckets))
         (h ((%hash-table-hash-fn ht) key capacity))
         (bucket (vector-ref buckets h))
         (equiv (%hash-table-equiv ht)))
    (if (eq? equiv eq?)
        (let loop ((lst bucket))
          (cond
            ((null? lst)
             (if (null? opt-thunk)
                 (error "hash-table-ref: key not found" key)
                 ((car opt-thunk))))
            ((eq? key (caar lst))
             (cdar lst))
            (else (loop (cdr lst)))))
        (let loop ((lst bucket))
          (cond
            ((null? lst)
             (if (null? opt-thunk)
                 (error "hash-table-ref: key not found" key)
                 ((car opt-thunk))))
            ((equiv key (caar lst))
             (cdar lst))
            (else (loop (cdr lst))))))))

(define (hash-table-ref/default ht key default)
  (hash-table-ref ht key (lambda () default)))

(define (%hash-table-resize! ht new-capacity)
  (let* ((old-buckets (%hash-table-buckets ht))
         (old-capacity (vector-length old-buckets))
         (new-buckets (make-vector new-capacity '()))
         (hash-fn (%hash-table-hash-fn ht)))
    (letrec ((insert-item (lambda (key val)
                            (let* ((h (hash-fn key new-capacity))
                                   (bucket (vector-ref new-buckets h)))
                              (vector-set! new-buckets h (cons (cons key val) bucket)))))
             (process-bucket (lambda (lst)
                               (if (null? lst)
                                   #f
                                   (begin
                                     (insert-item (caar lst) (cdar lst))
                                     (process-bucket (cdr lst))))))
             (loop (lambda (i)
                     (if (= i old-capacity)
                         #f
                         (begin
                           (process-bucket (vector-ref old-buckets i))
                           (loop (+ i 1)))))))
      (loop 0)
      (%set-hash-table-buckets! ht new-buckets))))

(define (hash-table-set! ht key value)
  (let* ((buckets (%hash-table-buckets ht))
         (capacity (vector-length buckets))
         (h ((%hash-table-hash-fn ht) key capacity))
         (bucket (vector-ref buckets h))
         (equiv (%hash-table-equiv ht)))
    (if (eq? equiv eq?)
        (let loop ((lst bucket))
          (cond
            ((null? lst)
             (vector-set! buckets h (cons (cons key value) bucket))
             (let ((new-size (+ (%hash-table-size ht) 1)))
               (%set-hash-table-size! ht new-size)
               (if (> new-size (* capacity 2))
                   (%hash-table-resize! ht (* capacity 2))
                   #f))
             #f)
            ((eq? key (caar lst))
             (set-cdr! (car lst) value)
             #f)
            (else (loop (cdr lst)))))
        (let loop ((lst bucket))
          (cond
            ((null? lst)
             (vector-set! buckets h (cons (cons key value) bucket))
             (let ((new-size (+ (%hash-table-size ht) 1)))
               (%set-hash-table-size! ht new-size)
               (if (> new-size (* capacity 2))
                   (%hash-table-resize! ht (* capacity 2))
                   #f))
             #f)
            ((equiv key (caar lst))
             (set-cdr! (car lst) value)
             #f)
            (else (loop (cdr lst))))))))

(define (hash-table-delete! ht key)
  (let* ((buckets (%hash-table-buckets ht))
         (capacity (vector-length buckets))
         (h ((%hash-table-hash-fn ht) key capacity))
         (bucket (vector-ref buckets h))
         (equiv (%hash-table-equiv ht)))
    (letrec ((remove-item (lambda (lst)
                            (cond
                              ((null? lst) '())
                              ((equiv key (caar lst))
                               (%set-hash-table-size! ht (- (%hash-table-size ht) 1))
                               (cdr lst))
                              (else (cons (car lst) (remove-item (cdr lst))))))))
      (vector-set! buckets h (remove-item bucket)))))

(define (hash-table-exists? ht key)
  (let* ((buckets (%hash-table-buckets ht))
         (capacity (vector-length buckets))
         (h ((%hash-table-hash-fn ht) key capacity))
         (bucket (vector-ref buckets h))
         (equiv (%hash-table-equiv ht)))
    (letrec ((loop (lambda (lst)
                     (cond
                       ((null? lst) #f)
                       ((equiv key (caar lst)) #t)
                       (else (loop (cdr lst)))))))
      (loop bucket))))

(define (hash-table-update! ht key updater . opt-thunk)
  (let ((default (if (null? opt-thunk)
                     (lambda () (error "hash-table-update!: key not found" key))
                     (car opt-thunk))))
    (hash-table-set! ht key (updater (hash-table-ref ht key default)))))

(define (hash-table-size ht) (%hash-table-size ht))

(define (hash-table-walk ht proc)
  (let* ((buckets (%hash-table-buckets ht))
         (capacity (vector-length buckets)))
    (letrec ((process-bucket (lambda (lst)
                               (if (null? lst)
                                   #f
                                   (begin
                                     (proc (caar lst) (cdar lst))
                                     (process-bucket (cdr lst))))))
             (loop (lambda (i)
                     (if (= i capacity)
                         #f
                         (begin
                           (process-bucket (vector-ref buckets i))
                           (loop (+ i 1)))))))
      (loop 0))))

(define (hash-table-fold proc init ht)
  (let ((acc-box (cons init '())))
    (hash-table-walk ht (lambda (key val)
                          (set-car! acc-box (proc key val (car acc-box)))))
    (car acc-box)))

(define (hash-table-keys ht)
  (hash-table-fold (lambda (key val acc) (cons key acc)) '() ht))

(define (hash-table-values ht)
  (hash-table-fold (lambda (key val acc) (cons val acc)) '() ht))

(define (hash-table->alist ht)
  (hash-table-fold (lambda (key val acc) (cons (cons key val) acc)) '() ht))

(define (alist->hash-table alist . opt)
  (let ((ht (cond
              ((null? opt) (make-hash-table))
              ((null? (cdr opt)) (make-hash-table (car opt)))
              ((null? (cddr opt)) (make-hash-table (car opt) (cadr opt)))
              (else (make-hash-table (car opt) (cadr opt) (caddr opt))))))
    (letrec ((loop (lambda (lst)
                     (if (null? lst)
                         ht
                         (begin
                           (hash-table-set! ht (caar lst) (cdar lst))
                           (loop (cdr lst)))))))
      (loop alist))))

(define (hash-table-copy ht)
  (let ((new-ht (make-hash-table (%hash-table-equiv ht)
                                 (%hash-table-hash-fn ht)
                                 (vector-length (%hash-table-buckets ht)))))
    (hash-table-walk ht (lambda (key val) (hash-table-set! new-ht key val)))
    new-ht))

(define (hash-table-merge! ht1 ht2)
  (hash-table-walk ht2 (lambda (key val) (hash-table-set! ht1 key val)))
  ht1)

(define (hash-table-update!/default ht key updater default-val)
  (hash-table-update! ht key updater (lambda () default-val)))


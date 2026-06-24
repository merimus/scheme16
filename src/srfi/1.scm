;; Ported SRFI-1 List Library subset for Scheme16

(define (xcons d a) (cons a d))

(define (cons* first . rest)
  (letrec ((recur (lambda (x xs)
                    (if (null? xs)
                        x
                        (cons x (recur (car xs) (cdr xs)))))))
    (recur first rest)))

(define (list-tabulate len proc)
  (letrec ((loop (lambda (i acc)
                   (if (< i 0)
                       acc
                       (loop (- i 1) (cons (proc i) acc))))))
    (loop (- len 1) '())))

(define (list-copy lst)
  (if (pair? lst)
      (cons (car lst) (list-copy (cdr lst)))
      lst))

(define (proper-list? x)
  (letrec ((loop (lambda (slow fast)
                   (cond
                     ((null? fast) #t)
                     ((not (pair? fast)) #f)
                     ((null? (cdr fast)) #t)
                     ((not (pair? (cdr fast))) #f)
                     ((eq? slow fast) #f)
                     (else (loop (cdr slow) (cddr fast)))))))
    (cond
      ((null? x) #t)
      ((not (pair? x)) #f)
      (else (loop x (cdr x))))))

(define (circular-list? x)
  (letrec ((loop (lambda (slow fast)
                   (cond
                     ((null? fast) #f)
                     ((not (pair? fast)) #f)
                     ((null? (cdr fast)) #f)
                     ((not (pair? (cdr fast))) #f)
                     ((eq? slow fast) #t)
                     (else (loop (cdr slow) (cddr fast)))))))
    (cond
      ((null? x) #f)
      ((not (pair? x)) #f)
      (else (loop x (cdr x))))))

(define (dotted-list? x)
  (letrec ((loop (lambda (slow fast)
                   (cond
                     ((null? fast) #f)
                     ((not (pair? fast)) #t)
                     ((null? (cdr fast)) #f)
                     ((not (pair? (cdr fast))) #t)
                     ((eq? slow fast) #f)
                     (else (loop (cdr slow) (cddr fast)))))))
    (cond
      ((null? x) #f)
      ((not (pair? x)) #t)
      (else (loop x (cdr x))))))

(define (null-list? x)
  (cond
    ((null? x) #t)
    ((pair? x) #f)
    (else (error "null-list?: expects a list" x))))

(define (fold kons knil lst)
  (letrec ((loop (lambda (l acc)
                   (if (null? l)
                       acc
                       (loop (cdr l) (kons (car l) acc))))))
    (loop lst knil)))

(define (fold-right kons knil lst)
  (letrec ((loop (lambda (l)
                   (if (null? l)
                       knil
                       (kons (car l) (loop (cdr l)))))))
    (loop lst)))

(define (pair-fold kons knil lst)
  (letrec ((loop (lambda (l acc)
                   (if (null? l)
                       acc
                       (loop (cdr l) (kons l acc))))))
    (loop lst knil)))

(define (pair-fold-right kons knil lst)
  (letrec ((loop (lambda (l)
                   (if (null? l)
                       knil
                       (kons l (loop (cdr l)))))))
    (loop lst)))

(define (reduce kons knil lst)
  (if (null? lst)
      knil
      (fold kons (car lst) (cdr lst))))

(define (reduce-right kons knil lst)
  (if (null? lst)
      knil
      (letrec ((recur (lambda (head tail)
                        (if (null? tail)
                            head
                            (kons head (recur (car tail) (cdr tail)))))))
        (recur (car lst) (cdr lst)))))

(define (filter pred lst)
  (letrec ((loop (lambda (l)
                   (cond
                     ((null? l) '())
                     ((pred (car l)) (cons (car l) (loop (cdr l))))
                     (else (loop (cdr l)))))))
    (loop lst)))

(define (partition pred lst)
  (letrec ((loop (lambda (l satisfied unsatisfied)
                   (if (null? l)
                       (cons (reverse satisfied) (reverse unsatisfied))
                       (if (pred (car l))
                           (loop (cdr l) (cons (car l) satisfied) unsatisfied)
                           (loop (cdr l) satisfied (cons (car l) unsatisfied)))))))
    (loop lst '() '())))

(define (remove pred lst)
  (filter (lambda (x) (not (pred x))) lst))

(define (find pred lst)
  (cond
    ((null? lst) #f)
    ((pred (car lst)) (car lst))
    (else (find pred (cdr lst)))))

(define (find-tail pred lst)
  (cond
    ((null? lst) #f)
    ((pred (car lst)) lst)
    (else (find-tail pred (cdr lst)))))

(define (any pred lst)
  (cond
    ((null? lst) #f)
    ((null? (cdr lst)) (pred (car lst)))
    (else (let ((res (pred (car lst))))
            (if res res (any pred (cdr lst)))))))

(define (every pred lst)
  (cond
    ((null? lst) #t)
    ((null? (cdr lst)) (pred (car lst)))
    (else (if (pred (car lst)) (every pred (cdr lst)) #f))))

(define (take lst n)
  (letrec ((loop (lambda (l i)
                   (if (= i 0)
                       '()
                       (cons (car l) (loop (cdr l) (- i 1)))))))
    (loop lst n)))

(define (drop lst n)
  (if (= n 0)
      lst
      (drop (cdr lst) (- n 1))))

(define (take-right lst n)
  (letrec ((loop (lambda (lead lag)
                   (if (null? lead)
                       lag
                       (loop (cdr lead) (cdr lag))))))
    (loop (drop lst n) lst)))

(define (drop-right lst n)
  (letrec ((loop (lambda (lead lag)
                   (if (null? lead)
                       '()
                       (cons (car lag) (loop (cdr lead) (cdr lag)))))))
    (loop (drop lst n) lst)))

(define (split-at lst n)
  (cons (take lst n) (drop lst n)))

(define (last lst)
  (if (null? (cdr lst))
      (car lst)
      (last (cdr lst))))

(define (last-pair lst)
  (if (null? (cdr lst))
      lst
      (last-pair (cdr lst))))

(define (zip lst1 . lists)
  (letrec ((any-null? (lambda (lsts)
                        (if (null? lsts) #f (or (null? (car lsts)) (any-null? (cdr lsts))))))
           (cars (lambda (lsts)
                   (if (null? lsts) '() (cons (caar lsts) (cars (cdr lsts))))))
           (cdrs (lambda (lsts)
                   (if (null? lsts) '() (cons (cdar lsts) (cdrs (cdr lsts))))))
           (loop (lambda (lsts)
                   (if (any-null? lsts)
                       '()
                       (cons (cars lsts) (loop (cdrs lsts)))))))
    (loop (cons lst1 lists))))

(define (unzip1 lst) (map (lambda (x) (car x)) lst))

(define (unzip2 lst)
  (cons (map (lambda (x) (car x)) lst) (cons (map cadr lst) '())))

(define (unzip3 lst)
  (cons (map (lambda (x) (car x)) lst) (cons (map cadr lst) (cons (map caddr lst) '()))))

(define (unzip4 lst)
  (cons (map (lambda (x) (car x)) lst) (cons (map cadr lst) (cons (map caddr lst) (cons (map cadddr lst) '())))))

(define (unzip5 lst)
  (cons (map (lambda (x) (car x)) lst) (cons (map cadr lst) (cons (map caddr lst) (cons (map cadddr lst) (cons (map (lambda (x) (car (cdr (cdr (cdr (cdr x)))))) lst) '()))))))

(define (count pred lst)
  (letrec ((loop (lambda (l acc)
                   (if (null? l)
                       acc
                       (loop (cdr l) (if (pred (car l)) (+ acc 1) acc))))))
    (loop lst 0)))

(define (append-map proc lst)
  (letrec ((loop (lambda (l acc)
                   (if (null? l)
                       (letrec ((rev-app (lambda (lists res)
                                           (if (null? lists)
                                               res
                                               (rev-app (cdr lists) (append (car lists) res))))))
                         (rev-app acc '()))
                       (loop (cdr l) (cons (proc (car l)) acc))))))
    (loop lst '())))

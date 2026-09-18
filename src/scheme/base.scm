(define (heap-object-type x)
  (if (%heap-ptr? x)
      (%heap-tag x)
      -1))




(define (%imag-zero? b)
  (cond
    ((integer? b) (%bin= b 0))
    ((flonum? b) (fl= b 0.0))
    ((and (%heap-ptr? b) (%bin= (%heap-tag b) 8))
     (%bin= (%heap-ref b 0) 0))
    (else #f)))

(define (rational? x)
  (or (integer? x)
      (and (%heap-ptr? x)
           (let ((t (%heap-tag x)))
             (or (%bin= t 8)
                 (and (%bin= t 9) (%imag-zero? (%heap-ref x 1)) (rational? (%heap-ref x 0))))))))

(define (real? x)
  (or (integer? x)
      (and (%heap-ptr? x)
           (let ((t (%heap-tag x)))
             (or (%bin= t 6) (%bin= t 8)
                 (and (%bin= t 9) (%imag-zero? (%heap-ref x 1))))))))

(define (complex? x)
  (or (integer? x)
      (and (%heap-ptr? x)
           (let ((t (%heap-tag x)))
             (or (%bin= t 6) (%bin= t 8) (%bin= t 9))))))

(define (allocate-rational num den)
  (let ((obj (allocate-raw-nursery-object 8 2)))
    (%heap-set! obj 0 num)
    (%heap-set! obj 1 den)
    obj))

(define (allocate-complex real imag)
  (let ((obj (allocate-raw-nursery-object 9 2)))
    (%heap-set! obj 0 real)
    (%heap-set! obj 1 imag)
    obj))

(define (numerator x)
  (cond
    ((integer? x) x)
    ((rational? x) (%heap-ref x 0))
    (else (error "numerator: expects a rational number" x))))

(define (denominator x)
  (cond
    ((integer? x) 1)
    ((rational? x) (%heap-ref x 1))
    (else (error "denominator: expects a rational number" x))))

(define (real-part x)
  (if (and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
      (%heap-ref x 0)
      x))

(define (imag-part x)
  (if (%heap-ptr? x)
      (let ((t (%heap-tag x)))
        (cond
          ((%bin= t 9) (%heap-ref x 1))
          ((%bin= t 6) 0.0)
          (else 0)))
      0))

(define (exact? x)
  (cond
    ((integer? x) #t)
    ((flonum? x) #f)
    ((rational? x) #t)
    ((complex? x) (and (exact? (real-part x)) (exact? (imag-part x))))
    (else #f)))

(define (inexact? x)
  (and (number? x) (not (exact? x))))

(define (number? x)
  (or (integer? x)
      (flonum? x)
      (rational? x)
      (complex? x)))

(define (exact x)
  (cond
    ((integer? x) x)
    ((flonum? x)
     (if (fl< x 0.0)
         (- 0 (exact (fl- 0.0 x)))
         (if (fl= x 0.0)
             0
             (let loop ((val x) (den 1))
               (let ((int-v (flonum->integer val)))
                 (if (or (fl= val (integer->flonum int-v)) (>= den 9007199254740992))
                     (make-rational int-v den)
                     (loop (fl* val 2.0) (* den 2))))))))
    ((and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
     (if (binary-= (%heap-ref x 1) 0)
         (exact (%heap-ref x 0))
         (make-rectangular (exact (%heap-ref x 0)) (exact (%heap-ref x 1)))))
    (else x)))

(define (inexact x)
  (cond
    ((flonum? x) x)
    ((integer? x) (integer->flonum x))
    ((rational? x)
     (fl/ (integer->flonum (numerator x))
          (integer->flonum (denominator x))))
    ((and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
     (if (binary-= (%heap-ref x 1) 0)
         (inexact (%heap-ref x 0))
         (make-rectangular (inexact (%heap-ref x 0)) (inexact (%heap-ref x 1)))))
    (else x)))

(define (%binary-gcd a b)
  (let ((u (abs a))
        (v (abs b)))
    (letrec ((loop (lambda (x y)
                     (if (= y 0)
                         x
                         (loop y (remainder x y))))))
      (loop u v))))

(define (gcd . args)
  (cond
    ((null? args) 0)
    ((null? (cdr args)) (abs (car args)))
    ((null? (cddr args)) (%binary-gcd (car args) (cadr args)))
    (else
     (let loop ((acc (car args)) (rest (cdr args)))
       (if (null? rest)
           (abs acc)
           (loop (%binary-gcd acc (car rest)) (cdr rest)))))))

(define (lcm . args)
  (cond
    ((null? args) 1)
    ((null? (cdr args)) (abs (car args)))
    (else
     (let loop ((acc (car args)) (rest (cdr args)))
       (if (null? rest)
           (abs acc)
           (let ((b (car rest)))
             (if (or (= acc 0) (= b 0))
                 0
                 (loop (quotient (* (abs acc) (abs b)) (%binary-gcd acc b))
                       (cdr rest)))))))))

(define (make-rational num den)
  (cond
    ((%bin= den 0) (error "division by zero in make-rational"))
    (else
     (let ((g (gcd num den)))
       (let ((n (quotient num g))
             (d (quotient den g)))
         (let ((n-final (if (%bin< d 0) (%bin- 0 n) n))
               (d-final (if (%bin< d 0) (%bin- 0 d) d)))
          (if (%bin= d-final 1)
              n-final
              (allocate-rational n-final d-final))))))))

(define (%complex-flonum? x)
  (and (%heap-ptr? x)
       (%bin= (%heap-tag x) 9)
       (flonum? (%heap-ref x 0))
       (flonum? (%heap-ref x 1))))

(define (make-rectangular real imag)
  (if (and (integer? imag) (%bin= imag 0))
      real
      (if (and (flonum? imag) (fl= imag 0.0))
          real
          (allocate-complex real imag))))

(define (coerce-to-complex x)
  (if (complex? x)
      x
      (make-rectangular x 0)))

(define (coerce-to-flonum x)
  (cond
    ((flonum? x) x)
    ((integer? x) (integer->flonum x))
    ((rational? x)
     (fl/ (integer->flonum (numerator x))
          (integer->flonum (denominator x))))
    ((and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
     (inexact (%heap-ref x 0)))
    (else (inexact x))))

(define (coerce-to-rational x)
  (cond
    ((rational? x) x)
    ((integer? x) (make-rational x 1))
    (else (error "cannot coerce to rational" x))))

(define (binary-= x y)
  (cond
    ((and (integer? x) (integer? y)) (%bin= x y))
    ((and (flonum? x) (flonum? y)) (fl= x y))
    ((and (integer? x) (flonum? y)) (fl= (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl= x (integer->flonum y)))
    ((and (real? x) (real? y))
     (if (or (flonum? x) (flonum? y)
             (and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
             (and (%heap-ptr? y) (%bin= (%heap-tag y) 9)))
         (fl= (coerce-to-flonum x) (coerce-to-flonum y))
         (let ((rx (coerce-to-rational x))
               (ry (coerce-to-rational y)))
           (and (%bin= (numerator rx) (numerator ry))
                (%bin= (denominator rx) (denominator ry))))))
    ((or (complex? x) (complex? y))
     (let ((cx (coerce-to-complex x))
           (cy (coerce-to-complex y)))
       (and (binary-= (real-part cx) (real-part cy))
            (binary-= (imag-part cx) (imag-part cy)))))
    (else #f)))

(define (binary-< x y)
  (cond
    ((and (integer? x) (integer? y)) (%bin< x y))
    ((and (flonum? x) (flonum? y)) (fl< x y))
    ((and (integer? x) (flonum? y)) (fl< (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl< x (integer->flonum y)))
    ((or (not (real? x)) (not (real? y)))
     (error "cannot compare complex numbers with <" x y))
    ((or (flonum? x) (flonum? y)
         (and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
         (and (%heap-ptr? y) (%bin= (%heap-tag y) 9)))
     (fl< (coerce-to-flonum x) (coerce-to-flonum y)))
    ((or (rational? x) (rational? y))
     (let ((rx (coerce-to-rational x))
           (ry (coerce-to-rational y)))
       (%bin< (%bin* (numerator rx) (denominator ry))
              (%bin* (numerator ry) (denominator rx)))))
    (else (error "invalid comparison types" x y))))

(define (binary-> x y) (binary-< y x))

(define (binary-<= x y)
  (cond
    ((and (integer? x) (integer? y)) (%bin<= x y))
    ((and (flonum? x) (flonum? y)) (fl<= x y))
    ((and (integer? x) (flonum? y)) (fl<= (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl<= x (integer->flonum y)))
    (else (or (binary-< x y) (binary-= x y)))))

(define (binary->= x y)
  (cond
    ((and (integer? x) (integer? y)) (%bin>= x y))
    ((and (flonum? x) (flonum? y)) (fl>= x y))
    ((and (integer? x) (flonum? y)) (fl>= (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl>= x (integer->flonum y)))
    (else (or (binary-> x y) (binary-= x y)))))

(define (binary-+ x y)
  (cond
    ((and (integer? x) (integer? y)) (%bin+ x y))
    ((and (flonum? x) (flonum? y)) (fl+ x y))
    ((and (integer? x) (flonum? y)) (fl+ (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl+ x (integer->flonum y)))
    ((and (%complex-flonum? x) (%complex-flonum? y))
     (allocate-complex (fl+ (%heap-ref x 0) (%heap-ref y 0))
                       (fl+ (%heap-ref x 1) (%heap-ref y 1))))
    ((and (%complex-flonum? x) (flonum? y))
     (allocate-complex (fl+ (%heap-ref x 0) y)
                       (%heap-ref x 1)))
    ((and (flonum? x) (%complex-flonum? y))
     (allocate-complex (fl+ x (%heap-ref y 0))
                       (%heap-ref y 1)))
    ((and (real? x) (real? y))
     (if (or (flonum? x) (flonum? y)
             (and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
             (and (%heap-ptr? y) (%bin= (%heap-tag y) 9)))
         (fl+ (coerce-to-flonum x) (coerce-to-flonum y))
         (let ((rx (coerce-to-rational x))
               (ry (coerce-to-rational y)))
           (make-rational (%bin+ (%bin* (numerator rx) (denominator ry))
                                 (%bin* (numerator ry) (denominator rx)))
                          (%bin* (denominator rx) (denominator ry))))))
    ((or (complex? x) (complex? y))
     (let ((cx (coerce-to-complex x))
           (cy (coerce-to-complex y)))
       (make-rectangular (binary-+ (real-part cx) (real-part cy))
                         (binary-+ (imag-part cx) (imag-part cy)))))
    (else (error "invalid types for +" x y))))

(define (binary-- x y)
  (cond
    ((and (integer? x) (integer? y)) (%bin- x y))
    ((and (flonum? x) (flonum? y)) (fl- x y))
    ((and (integer? x) (flonum? y)) (fl- (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl- x (integer->flonum y)))
    ((and (%complex-flonum? x) (%complex-flonum? y))
     (allocate-complex (fl- (%heap-ref x 0) (%heap-ref y 0))
                       (fl- (%heap-ref x 1) (%heap-ref y 1))))
    ((and (%complex-flonum? x) (flonum? y))
     (allocate-complex (fl- (%heap-ref x 0) y)
                       (%heap-ref x 1)))
    ((and (flonum? x) (%complex-flonum? y))
     (allocate-complex (fl- x (%heap-ref y 0))
                       (fl- 0.0 (%heap-ref y 1))))
    ((and (real? x) (real? y))
     (if (or (flonum? x) (flonum? y)
             (and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
             (and (%heap-ptr? y) (%bin= (%heap-tag y) 9)))
         (fl- (coerce-to-flonum x) (coerce-to-flonum y))
         (let ((rx (coerce-to-rational x))
               (ry (coerce-to-rational y)))
           (make-rational (%bin- (%bin* (numerator rx) (denominator ry))
                                 (%bin* (numerator ry) (denominator rx)))
                          (%bin* (denominator rx) (denominator ry))))))
    ((or (complex? x) (complex? y))
     (let ((cx (coerce-to-complex x))
           (cy (coerce-to-complex y)))
       (make-rectangular (binary-- (real-part cx) (real-part cy))
                         (binary-- (imag-part cx) (imag-part cy)))))
    (else (error "invalid types for -" x y))))

(define (binary-* x y)
  (cond
    ((and (integer? x) (integer? y)) (%bin* x y))
    ((and (flonum? x) (flonum? y)) (fl* x y))
    ((and (integer? x) (flonum? y)) (fl* (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl* x (integer->flonum y)))
    ((and (%complex-flonum? x) (%complex-flonum? y))
     (let ((rx (%heap-ref x 0)) (ix (%heap-ref x 1))
           (ry (%heap-ref y 0)) (iy (%heap-ref y 1)))
       (allocate-complex (fl- (fl* rx ry) (fl* ix iy))
                         (fl+ (fl* rx iy) (fl* ix ry)))))
    ((and (%complex-flonum? x) (flonum? y))
     (allocate-complex (fl* (%heap-ref x 0) y)
                       (fl* (%heap-ref x 1) y)))
    ((and (flonum? x) (%complex-flonum? y))
     (allocate-complex (fl* x (%heap-ref y 0))
                       (fl* x (%heap-ref y 1))))
    ((and (real? x) (real? y))
     (if (or (flonum? x) (flonum? y)
             (and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
             (and (%heap-ptr? y) (%bin= (%heap-tag y) 9)))
         (fl* (coerce-to-flonum x) (coerce-to-flonum y))
         (let ((rx (coerce-to-rational x))
               (ry (coerce-to-rational y)))
           (make-rational (%bin* (numerator rx) (numerator ry))
                          (%bin* (denominator rx) (denominator ry))))))
    ((or (complex? x) (complex? y))
     (let ((cx (coerce-to-complex x))
           (cy (coerce-to-complex y)))
       (let ((rx (real-part cx)) (ix (imag-part cx))
             (ry (real-part cy)) (iy (imag-part cy)))
         (make-rectangular (binary-- (binary-* rx ry) (binary-* ix iy))
                           (binary-+ (binary-* rx iy) (binary-* ix ry))))))
    (else (error "invalid types for *" x y))))

(define (binary-/ x y)
  (cond
    ((and (integer? x) (integer? y))
     (make-rational x y))
    ((and (flonum? x) (flonum? y)) (fl/ x y))
    ((and (integer? x) (flonum? y)) (fl/ (integer->flonum x) y))
    ((and (flonum? x) (integer? y)) (fl/ x (integer->flonum y)))
    ((and (%complex-flonum? x) (flonum? y))
     (allocate-complex (fl/ (%heap-ref x 0) y)
                       (fl/ (%heap-ref x 1) y)))
    ((and (%complex-flonum? x) (%complex-flonum? y))
     (let ((rx (%heap-ref x 0)) (ix (%heap-ref x 1))
           (ry (%heap-ref y 0)) (iy (%heap-ref y 1)))
       (let ((denom (fl+ (fl* ry ry) (fl* iy iy))))
         (allocate-complex (fl/ (fl+ (fl* rx ry) (fl* ix iy)) denom)
                           (fl/ (fl- (fl* ix ry) (fl* rx iy)) denom)))))
    ((and (real? x) (real? y))
     (if (or (flonum? x) (flonum? y)
             (and (%heap-ptr? x) (%bin= (%heap-tag x) 9))
             (and (%heap-ptr? y) (%bin= (%heap-tag y) 9)))
         (fl/ (coerce-to-flonum x) (coerce-to-flonum y))
         (let ((rx (coerce-to-rational x))
               (ry (coerce-to-rational y)))
           (make-rational (%bin* (numerator rx) (denominator ry))
                          (%bin* (denominator rx) (numerator ry))))))
    ((or (complex? x) (complex? y))
     (let ((cx (coerce-to-complex x))
           (cy (coerce-to-complex y)))
       (let ((rx (real-part cx)) (ix (imag-part cx))
             (ry (real-part cy)) (iy (imag-part cy)))
         (let ((denom (binary-+ (binary-* ry ry) (binary-* iy iy))))
           (make-rectangular (binary-/ (binary-+ (binary-* rx ry) (binary-* ix iy)) denom)
                             (binary-/ (binary-- (binary-* ix ry) (binary-* rx iy)) denom))))))
    (else (error "invalid types for /" x y))))

(define (+ . args)
  (if (null? args)
      0
      (letrec ((loop (lambda (acc rest)
                       (if (null? rest)
                           acc
                           (loop (binary-+ acc (car rest)) (cdr rest))))))
        (loop (car args) (cdr args)))))

(define (* . args)
  (if (null? args)
      1
      (letrec ((loop (lambda (acc rest)
                       (if (null? rest)
                           acc
                           (loop (binary-* acc (car rest)) (cdr rest))))))
        (loop (car args) (cdr args)))))

(define (- x . args)
  (if (null? args)
      (binary-- 0 x)
      (letrec ((loop (lambda (acc rest)
                       (if (null? rest)
                           acc
                           (loop (binary-- acc (car rest)) (cdr rest))))))
        (loop x args))))

;; Fixnum boundary constants
(define %fixnum-min -1152921504606846976) ;; -2^60: smallest 61-bit signed fixnum
(define %fixnum-min-string "-1152921504606846976")

(define (number->string n . opt-radix)
  (let ((radix (if (null? opt-radix) 10 (car opt-radix))))
    (cond
      ((flonum? n) (flonum->string n))
      ((and (integer? n) (and (= radix 10) (= n %fixnum-min))) %fixnum-min-string)
      ((and (integer? n) (= n 0)) "0")
      ((and (integer? n) (< n 0)) (string-append "-" (number->string (- 0 n) radix)))
      ((integer? n)
       (letrec ((digit->char (lambda (d)
                               (if (< d 10)
                                   (integer->char (+ 48 d))
                                   (integer->char (+ 87 d)))))
                (loop (lambda (x acc)
                        (if (= x 0)
                            (list->string acc)
                            (loop (quotient x radix)
                                  (cons (digit->char (remainder x radix)) acc))))))
         (loop n '())))
      ((and (%heap-ptr? n) (%bin= (%heap-tag n) 8))
       (string-append (number->string (numerator n) radix) "/" (number->string (denominator n) radix)))
      ((and (%heap-ptr? n) (%bin= (%heap-tag n) 9))
       (let ((r (real-part n))
             (i (imag-part n)))
         (string-append (number->string r radix)
                        (if (or (and (integer? i) (>= i 0))
                                (and (flonum? i) (fl>= i 0.0)))
                            "+"
                            "")
                        (number->string i radix)
                        "i")))
      (else
       (error "number->string expects a number" n)))))



(define (/ x . args)
  (if (null? args)
      (binary-/ 1 x)
      (letrec ((loop (lambda (acc rest)
                       (if (null? rest)
                           acc
                           (loop (binary-/ acc (car rest)) (cdr rest))))))
        (loop x args))))

(define (= x . args)
  (if (null? args)
      #t
      (letrec ((loop (lambda (prev rest)
                       (if (null? rest)
                           #t
                           (if (binary-= prev (car rest))
                               (loop (car rest) (cdr rest))
                               #f)))))
        (loop x args))))

(define (< x . args)
  (if (null? args)
      #t
      (letrec ((loop (lambda (prev rest)
                       (if (null? rest)
                           #t
                           (if (binary-< prev (car rest))
                               (loop (car rest) (cdr rest))
                               #f)))))
        (loop x args))))

(define (> x . args)
  (if (null? args)
      #t
      (letrec ((loop (lambda (prev rest)
                       (if (null? rest)
                           #t
                           (if (binary-> prev (car rest))
                               (loop (car rest) (cdr rest))
                               #f)))))
        (loop x args))))

(define (<= x . args)
  (if (null? args)
      #t
      (letrec ((loop (lambda (prev rest)
                       (if (null? rest)
                           #t
                           (if (binary-<= prev (car rest))
                               (loop (car rest) (cdr rest))
                               #f)))))
        (loop x args))))

(define (>= x . args)
  (if (null? args)
      #t
      (letrec ((loop (lambda (prev rest)
                       (if (null? rest)
                           #t
                           (if (binary->= prev (car rest))
                               (loop (car rest) (cdr rest))
                               #f)))))
        (loop x args))))

;; Standard helper definitions
(define (not x) (if x #f #t))

(define (eqv? x y)
  (if (eq? x y)
      #t
      (cond
        ((and (number? x) (number? y))
         (if (or (and (exact? x) (inexact? y))
                 (and (inexact? x) (exact? y)))
             #f
             (cond
               ((and (integer? x) (integer? y)) (= x y))
               ((and (flonum? x) (flonum? y))
                (if (and (%nan? x) (%nan? y)) #t (fl= x y)))
               ((and (rational? x) (rational? y))
                (and (= (numerator x) (numerator y))
                     (= (denominator x) (denominator y))))
               ((and (complex? x) (complex? y))
                (and (eqv? (real-part x) (real-part y))
                     (eqv? (imag-part x) (imag-part y))))
               (else #f))))
        (else #f))))

(define (list? x)
  (let loop ((slow x) (fast x))
    (cond
      ((null? fast) #t)
      ((not (pair? fast)) #f)
      ((null? (cdr fast)) #t)
      ((not (pair? (cdr fast))) #f)
      (else
       (let ((next-slow (cdr slow))
             (next-fast (cddr fast)))
         (if (eq? next-slow next-fast)
             #f
             (loop next-slow next-fast)))))))

(define (string-compare s1 s2)
  (let ((len1 (string-length s1))
        (len2 (string-length s2)))
    (let ((min-len (min len1 len2)))
      (letrec ((loop (lambda (i)
                       (if (= i min-len)
                           (- len1 len2)
                           (let ((c1 (string-ref-int s1 i))
                                 (c2 (string-ref-int s2 i)))
                             (if (= c1 c2)
                                 (loop (+ i 1))
                                 (- c1 c2)))))))
        (loop 0)))))

(define (string=? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (= (string-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (= (string-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string<? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (< (string-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (< (string-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string>? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (> (string-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (> (string-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string<=? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (<= (string-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (<= (string-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string>=? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (>= (string-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (>= (string-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (equal? x y)
  (cond
    ((eqv? x y) #t)
    ((and (string? x) (string? y)) (string=? x y))
    ((and (not (pair? x)) (not (vector? x)) (not (bytevector? x))
          (not (pair? y)) (not (vector? y)) (not (bytevector? y)))
     #f)
    (else
     (let ((last-a #f) (last-b #f))
       (letrec ((simple-equal?
                 (lambda (a b depth)
                   (cond
                     ((eqv? a b) #t)
                     ((and (eq? a last-a) (eq? b last-b)) #t)
                     ((and (pair? a) (pair? b))
                      (let loop ((p1 a) (p2 b) (steps 0))
                        (cond
                          ((eqv? p1 p2) #t)
                          ((and (eq? p1 last-a) (eq? p2 last-b)) #t)
                          ((> steps 10000) 'deep)
                          ((and (pair? p1) (pair? p2))
                           (if (eqv? (car p1) (car p2))
                               (loop (cdr p1) (cdr p2) (+ steps 1))
                               (if (> depth 32)
                                   'deep
                                   (let ((car-res (simple-equal? (car p1) (car p2) (+ depth 1))))
                                     (cond
                                       ((eq? car-res #t)
                                        (set! last-a (car p1))
                                        (set! last-b (car p2))
                                        (loop (cdr p1) (cdr p2) (+ steps 1)))
                                       (else car-res))))))
                          (else (simple-equal? p1 p2 depth)))))
                     ((and (string? a) (string? b)) (string=? a b))
                     ((and (vector? a) (vector? b))
                      (let ((len1 (vector-length a)))
                        (if (= len1 (vector-length b))
                            (if (> depth 32)
                                'deep
                                (letrec ((vloop (lambda (i)
                                                  (if (= i len1)
                                                      #t
                                                      (let ((el-res (simple-equal? (vector-ref a i) (vector-ref b i) (+ depth 1))))
                                                        (if (eq? el-res #t)
                                                            (vloop (+ i 1))
                                                            el-res))))))
                                  (vloop 0)))
                            #f)))
                     ((and (bytevector? a) (bytevector? b))
                      (let ((len1 (bytevector-length a))
                            (len2 (bytevector-length b)))
                        (if (= len1 len2)
                            (letrec ((bloop (lambda (i)
                                              (if (= i len1)
                                                  #t
                                                  (if (= (bytevector-u8-ref a i) (bytevector-u8-ref b i))
                                                      (bloop (+ i 1))
                                                      #f)))))
                              (bloop 0))
                            #f)))
                     (else #f)))))
         (let ((res (simple-equal? x y 0)))
           (if (not (eq? res 'deep))
               res
               (let ((ht (make-vector 2048 '())))
                 (letrec ((hash (lambda (obj)
                                  (let ((addr (%object-address obj)))
                                    (%and (%xor (%ashift addr -3) (%ashift addr -11)) 2047))))
                          (tbl-ref (lambda (a)
                                     (let loop ((lst (vector-ref ht (hash a))))
                                       (cond
                                         ((null? lst) #f)
                                         ((eq? a (caar lst)) (cdar lst))
                                         (else (loop (cdr lst)))))))
                          (tbl-set! (lambda (a b)
                                      (let ((h (hash a)))
                                        (vector-set! ht h (cons (cons a b) (vector-ref ht h))))))
                          (eq-rec? (lambda (a b)
                                     (cond
                                       ((eqv? a b) #t)
                                       ((and (pair? a) (pair? b))
                                        (let ((prev (tbl-ref a)))
                                          (if prev
                                              (eq? prev b)
                                              (begin
                                                (tbl-set! a b)
                                                (and (eq-rec? (car a) (car b))
                                                     (eq-rec? (cdr a) (cdr b)))))))
                                       ((and (vector? a) (vector? b))
                                        (let ((len1 (vector-length a))
                                              (len2 (vector-length b)))
                                          (if (= len1 len2)
                                              (let ((prev (tbl-ref a)))
                                                (if prev
                                                    (eq? prev b)
                                                    (begin
                                                      (tbl-set! a b)
                                                      (letrec ((vloop (lambda (i)
                                                                        (if (= i len1)
                                                                            #t
                                                                            (if (eq-rec? (vector-ref a i) (vector-ref b i))
                                                                                (vloop (+ i 1))
                                                                                #f)))))
                                                        (vloop 0)))))
                                              #f)))
                                       ((and (string? a) (string? b)) (string=? a b))
                                       ((and (bytevector? a) (bytevector? b))
                                        (let ((len1 (bytevector-length a))
                                              (len2 (bytevector-length b)))
                                          (if (= len1 len2)
                                              (letrec ((bloop (lambda (i)
                                                                (if (= i len1)
                                                                    #t
                                                                    (if (= (bytevector-u8-ref a i) (bytevector-u8-ref b i))
                                                                        (bloop (+ i 1))
                                                                        #f)))))
                                                (bloop 0))
                                              #f)))
                                       (else #f)))))
                   (eq-rec? x y))))))))))

;; List Utilities
(define (map proc lst . lsts)
  (cond
    ((null? lsts)
     (letrec ((loop (lambda (l)
                      (if (null? l)
                          '()
                          (cons (proc (car l)) (loop (cdr l)))))))
       (loop lst)))
    ((null? (cdr lsts))
     (letrec ((loop (lambda (l1 l2)
                      (if (or (null? l1) (null? l2))
                          '()
                          (cons (proc (car l1) (car l2))
                                (loop (cdr l1) (cdr l2)))))))
       (loop lst (car lsts))))
    ((null? (cddr lsts))
     (letrec ((loop (lambda (l1 l2 l3)
                      (if (or (null? l1) (null? l2) (null? l3))
                          '()
                          (cons (proc (car l1) (car l2) (car l3))
                                (loop (cdr l1) (cdr l2) (cdr l3)))))))
       (loop lst (car lsts) (cadr lsts))))
    (else
     (letrec ((any-null? (lambda (ls)
                           (if (null? ls)
                               #f
                               (if (null? (car ls))
                                   #t
                                   (any-null? (cdr ls))))))
              (cars (lambda (ls)
                      (if (null? ls)
                          '()
                          (cons (caar ls) (cars (cdr ls))))))
              (cdrs (lambda (ls)
                      (if (null? ls)
                          '()
                          (cons (cdar ls) (cdrs (cdr ls))))))
              (loop (lambda (ls)
                      (if (any-null? ls)
                          '()
                          (cons (apply proc (cars ls))
                                (loop (cdrs ls)))))))
       (loop (cons lst lsts))))))

(define (for-each proc lst . lsts)
  (cond
    ((null? lsts)
     (letrec ((loop (lambda (l)
                      (if (null? l)
                          #t
                          (begin (proc (car l)) (loop (cdr l)))))))
       (loop lst)))
    ((null? (cdr lsts))
     (letrec ((loop (lambda (l1 l2)
                      (if (or (null? l1) (null? l2))
                          #t
                          (begin (proc (car l1) (car l2)) (loop (cdr l1) (cdr l2)))))))
       (loop lst (car lsts))))
    ((null? (cddr lsts))
     (letrec ((loop (lambda (l1 l2 l3)
                      (if (or (null? l1) (null? l2) (null? l3))
                          #t
                          (begin (proc (car l1) (car l2) (car l3)) (loop (cdr l1) (cdr l2) (cdr l3)))))))
       (loop lst (car lsts) (cadr lsts))))
    (else
     (letrec ((any-null? (lambda (ls)
                           (if (null? ls)
                               #f
                               (if (null? (car ls))
                                   #t
                                   (any-null? (cdr ls))))))
              (cars (lambda (ls)
                      (if (null? ls)
                          '()
                          (cons (caar ls) (cars (cdr ls))))))
              (cdrs (lambda (ls)
                      (if (null? ls)
                          '()
                          (cons (cdar ls) (cdrs (cdr ls))))))
              (loop (lambda (ls)
                      (if (any-null? ls)
                          #t
                          (begin (apply proc (cars ls)) (loop (cdrs ls)))))))
       (loop (cons lst lsts))))))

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
(define (caar x) (car (car x)))
(define (cdar x) (cdr (car x)))

(define (%append-binary lst1 lst2)
  (if (null? lst1)
      lst2
      (letrec ((loop (lambda (l acc)
                       (if (null? l)
                           acc
                           (loop (cdr l) (cons (car l) acc))))))
        (loop (reverse lst1) lst2))))

(define (append . lists)
  (cond
    ((null? lists) '())
    ((null? (cdr lists)) (car lists))
    ((null? (cddr lists)) (%append-binary (car lists) (cadr lists)))
    (else
     (letrec ((append-list
               (lambda (ls)
                 (if (null? (cdr ls))
                     (car ls)
                     (%append-binary (car ls) (append-list (cdr ls)))))))
       (append-list lists)))))


(define (member x lst . opt-compare)
  (if (null? opt-compare)
      (letrec ((loop (lambda (l)
                       (if (null? l)
                           #f
                           (if (equal? x (car l))
                               l
                               (loop (cdr l)))))))
        (loop lst))
      (let ((compare (car opt-compare)))
        (letrec ((loop (lambda (l)
                         (if (null? l)
                             #f
                             (if (compare x (car l))
                                 l
                                 (loop (cdr l)))))))
          (loop lst)))))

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

(define (assoc x alist . opt-compare)
  (if (null? opt-compare)
      (letrec ((loop (lambda (al)
                       (if (null? al)
                           #f
                           (let ((entry (car al)))
                             (if (equal? x (car entry))
                                 entry
                                 (loop (cdr al))))))))
        (loop alist))
      (let ((compare (car opt-compare)))
        (letrec ((loop (lambda (al)
                         (if (null? al)
                             #f
                             (let ((entry (car al)))
                               (if (compare x (car entry))
                                   entry
                                   (loop (cdr al))))))))
          (loop alist)))))

(define (assq x alist)
  (let loop ((al alist))
    (if (pair? al)
        (let ((entry (car al)))
          (if (and (pair? entry) (eq? x (car entry)))
              entry
              (let ((next (cdr al)))
                (if (pair? next)
                    (let ((entry2 (car next)))
                      (if (and (pair? entry2) (eq? x (car entry2)))
                          entry2
                          (loop (cdr next))))
                    #f))))
        #f)))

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
(define (zero? x)
  (if (%bignum? x) #f (= x 0)))

(define (positive? x)
  (if (%bignum? x)
      (%bin= (%bignum-sign x) 1)
      (> x 0)))

(define (negative? x)
  (if (%bignum? x)
      (%bin= (%bignum-sign x) -1)
      (< x 0)))

(define (abs x)
  (if (%bignum? x)
      (%bignum-abs x)
      (if (< x 0)
          (- 0 x)
          x)))

(define (even? n)
  (if (%bignum? n)
      (%bin= (%and (%bignum-ref n 0) 1) 0)
      (if (exact-integer? n)
          (= (remainder n 2) 0)
          (= (remainder (exact n) 2) 0))))

(define (odd? n) (not (even? n)))

(define (max x . rest)
  (if (null? rest)
      x
      (letrec ((loop (lambda (acc l)
                       (if (null? l)
                           acc
                           (loop (if (> acc (car l)) acc (car l)) (cdr l))))))
        (loop x rest))))

(define (min x . rest)
  (if (null? rest)
      x
      (letrec ((loop (lambda (acc l)
                       (if (null? l)
                           acc
                           (loop (if (< acc (car l)) acc (car l)) (cdr l))))))
        (loop x rest))))

;; Standard Macros (standard templates)

(define (list . args) args)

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
  (syntax-rules (else =>)
    ((cond (else))
     (void))
    ((cond (else result1 result2 ...))
     (begin result1 result2 ...))
    ((cond (test => recipient))
     (let ((temp test))
       (if temp (recipient temp) (void))))
    ((cond (test => recipient) clause1 clause2 ...)
     (let ((temp test))
       (if temp
           (recipient temp)
           (cond clause1 clause2 ...))))
    ((cond (test))
     (let ((temp test))
       (if temp temp (void))))
    ((cond (test) clause1 clause2 ...)
     (let ((temp test))
       (if temp
           temp
           (cond clause1 clause2 ...))))
    ((cond (test result1 result2 ...))
     (if test (begin result1 result2 ...) (void)))
    ((cond (test result1 result2 ...) clause1 clause2 ...)
     (if test
         (begin result1 result2 ...)
         (cond clause1 clause2 ...)))))

(define-syntax case-test
  (syntax-rules ()
    ((case-test key ())
     #f)
    ((case-test key (atom))
     (eqv? key 'atom))
    ((case-test key (atom atoms ...))
     (or (eqv? key 'atom)
         (case-test key (atoms ...))))))

(define-syntax case
  (syntax-rules (else)
    ((case key (else result1 result2 ...))
     (begin result1 result2 ...))
    ((case key ((atoms ...) result1 result2 ...))
     (if (case-test key (atoms ...))
         (begin result1 result2 ...)
         (void)))
    ((case key ((atoms ...) result1 result2 ...) clause1 clause2 ...)
     (if (case-test key (atoms ...))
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
                 (test)
                 (command ...))
     (letrec ((loop (lambda (v ...)
                      (let ((res test))
                        (if res
                            res
                            (begin
                              command ...
                              (loop s ...)))))))
       (loop i ...)))
    ((%do-helper (v ...) (i ...) (s ...)
                 ()
                 (test expr ...)
                 (command ...))
     (letrec ((loop (lambda (v ...)
                      (if test
                          (begin expr ...)
                          (begin
                            command ...
                            (loop s ...))))))
       (loop i ...)))))



(define (display x . opt-port)
  (let ((p (if (null? opt-port) (current-output-port) (car opt-port))))
    (cond
      ((char? x)
       (write-char x p))
      ((string? x)
       (write-string x p))
      ((pair? x)
       (begin
         (write-char (integer->char 40) p)
         (display (car x) p)
         (letrec ((loop (lambda (lst)
                          (cond
                            ((null? lst)
                             (write-char (integer->char 41) p))
                            ((pair? lst)
                             (begin
                               (write-char (integer->char 32) p)
                               (display (car lst) p)
                               (loop (cdr lst))))
                            (else
                             (begin
                               (write-char (integer->char 32) p)
                               (write-char (integer->char 46) p)
                               (write-char (integer->char 32) p)
                               (display lst p)
                               (write-char (integer->char 41) p)))))))
           (loop (cdr x)))))
      (else
       (cond
         ((null? x) (begin
                      (write-char (integer->char 40) p)
                      (write-char (integer->char 41) p)))
         ((boolean? x) (if x
                           (begin
                             (write-char (integer->char 35) p)
                             (write-char (integer->char 116) p))
                           (begin
                             (write-char (integer->char 35) p)
                             (write-char (integer->char 102) p))))
         ((integer? x) (display (number->string x) p))
         ((symbol? x) (display (symbol->string x) p))
         ((flonum? x) (display (flonum->string x) p))
         ((rational? x)
          (begin
            (display (numerator x) p)
            (write-char (integer->char 47) p)
            (display (denominator x) p)))
         ((complex? x)
          (let ((r (real-part x))
                (i (imag-part x)))
            (begin
              (display r p)
              (if (or (and (integer? i) (>= i 0))
                      (and (flonum? i) (fl>= i 0.0)))
                  (write-char (integer->char 43) p)
                  (void))
              (display i p)
              (write-char (integer->char 105) p))))
         ((eof-object? x) (begin
                            (write-char (integer->char 35) p)
                            (write-char (integer->char 60) p)
                            (write-char (integer->char 101) p)
                            (write-char (integer->char 111) p)
                            (write-char (integer->char 102) p)
                            (write-char (integer->char 62) p)))
         (else
          (begin
            (write-char (integer->char 35) p)
            (write-char (integer->char 60) p)
            (display "unknown" p)
            (write-char (integer->char 62) p))))))))

(define (write-char-representation c p)
  (let ((code (char->integer c)))
    (cond
      ((= code 10) (write-string "#\\newline" p))
      ((= code 32) (write-string "#\\space" p))
      ((= code 9)  (write-string "#\\tab" p))
      ((= code 13) (write-string "#\\return" p))
      (else
       (write-char (integer->char 35) p)
       (write-char (integer->char 92) p)
       (write-char c p)))))

(define (write x . opt-port)
  (let ((p (if (null? opt-port) (current-output-port) (car opt-port))))
    (cond
      ((char? x) (write-char-representation x p))
      ((pair? x)
       (begin
         (write-char (integer->char 40) p)
         (write (car x) p)
         (letrec ((loop (lambda (lst)
                          (cond
                            ((null? lst)
                             (write-char (integer->char 41) p))
                            ((pair? lst)
                             (begin
                               (write-char (integer->char 32) p)
                               (write (car lst) p)
                               (loop (cdr lst))))
                            (else
                             (begin
                               (write-char (integer->char 32) p)
                               (write-char (integer->char 46) p)
                               (write-char (integer->char 32) p)
                               (write lst p)
                               (write-char (integer->char 41) p)))))))
           (loop (cdr x)))))
      ((vector? x)
       (let ((len (vector-length x)))
         (write-char (integer->char 35) p)
         (write-char (integer->char 40) p)
         (letrec ((loop (lambda (i)
                          (if (= i len)
                              (write-char (integer->char 41) p)
                              (begin
                               (if (> i 0) (write-char (integer->char 32) p) (void))
                               (write (vector-ref x i) p)
                               (loop (+ i 1)))))))
           (loop 0))))
      (else (display x p)))))

(define (newline . opt-port)
  (let ((p (if (null? opt-port) (current-output-port) (car opt-port))))
    (write-char-int 10 p)))

(define (make-vector size . opt-fill)
  (let ((vec (allocate-raw-nursery-object 4 size)))
    (if (or (null? opt-fill) (eq? (car opt-fill) #f))
        vec
        (let ((fill (car opt-fill)))
          (letrec ((loop (lambda (i)
                           (if (%bin= i size)
                               vec
                               (begin
                                 (vector-set! vec i fill)
                                 (loop (%bin+ i 1)))))))
            (loop 0))))))

(define (make-bytevector size . opt-fill)
  (let ((bv (allocate-raw-nursery-object 5 size)))
    (if (or (null? opt-fill) (eq? (car opt-fill) 0))
        bv
        (let ((fill (car opt-fill)))
          (letrec ((loop (lambda (i)
                           (if (%bin= i size)
                               bv
                               (begin
                                 (bytevector-u8-set! bv i fill)
                                 (loop (%bin+ i 1)))))))
            (loop 0))))))

(define (bytevector . bytes)
  (let* ((len (length bytes))
         (bv (make-bytevector len 0)))
    (letrec ((loop (lambda (bs i)
                     (if (null? bs)
                         bv
                         (begin
                           (bytevector-u8-set! bv i (car bs))
                           (loop (cdr bs) (+ i 1)))))))
      (loop bytes 0))))

(define (bytevector->list bv . args)
  (let* ((len (bytevector-length bv))
         (start (if (null? args) 0 (car args)))
         (end (if (or (null? args) (null? (cdr args))) len (cadr args))))
    (letrec ((loop (lambda (i acc)
                     (if (< i start)
                         acc
                         (loop (- i 1) (cons (bytevector-u8-ref bv i) acc))))))
      (loop (- end 1) '()))))

(define (vector->list vec . args)
  (let* ((len (vector-length vec))
         (start (if (null? args) 0 (car args)))
         (end (if (or (null? args) (null? (cdr args))) len (cadr args))))
    (letrec ((loop (lambda (i acc)
                     (if (< i start)
                         acc
                         (loop (- i 1) (cons (vector-ref vec i) acc))))))
      (loop (- end 1) '()))))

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

(define (vector . args)
  (list->vector args))

(define (vector-fill! vec fill . args)
  (let* ((len (vector-length vec))
         (start (if (null? args) 0 (car args)))
         (end (if (or (null? args) (null? (cdr args))) len (cadr args))))
    (letrec ((loop (lambda (i)
                     (if (= i end)
                         vec
                         (begin
                           (vector-set! vec i fill)
                           (loop (+ i 1)))))))
      (loop start))))

(define (vector-copy vec . args)
  (let* ((len (vector-length vec))
         (start (if (null? args) 0 (car args)))
         (end (if (or (null? args) (null? (cdr args))) len (cadr args)))
         (new-len (- end start))
         (new-vec (make-vector new-len #f)))
    (letrec ((loop (lambda (i)
                     (if (= i new-len)
                         new-vec
                         (begin
                           (vector-set! new-vec i (vector-ref vec (+ start i)))
                           (loop (+ i 1)))))))
      (loop 0))))

(define (vector-map proc vec . vecs)
  (cond
    ((null? vecs)
     (let* ((len (vector-length vec))
            (new-vec (make-vector len #f)))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            new-vec
                            (begin
                              (vector-set! new-vec i (proc (vector-ref vec i)))
                              (loop (+ i 1)))))))
         (loop 0))))
    ((null? (cdr vecs))
     (let* ((vec2 (car vecs))
            (len (min (vector-length vec) (vector-length vec2)))
            (new-vec (make-vector len #f)))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            new-vec
                            (begin
                              (vector-set! new-vec i (proc (vector-ref vec i) (vector-ref vec2 i)))
                              (loop (+ i 1)))))))
         (loop 0))))
    ((null? (cddr vecs))
     (let* ((vec2 (car vecs))
            (vec3 (cadr vecs))
            (len (min (vector-length vec) (min (vector-length vec2) (vector-length vec3))))
            (new-vec (make-vector len #f)))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            new-vec
                            (begin
                              (vector-set! new-vec i (proc (vector-ref vec i) (vector-ref vec2 i) (vector-ref vec3 i)))
                              (loop (+ i 1)))))))
         (loop 0))))
    (else
     (let* ((all-vecs (cons vec vecs))
            (lengths (map vector-length all-vecs))
            (len (apply min lengths))
            (new-vec (make-vector len #f)))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            new-vec
                            (begin
                              (vector-set! new-vec i (apply proc (map (lambda (v) (vector-ref v i)) all-vecs)))
                              (loop (+ i 1)))))))
         (loop 0))))))

(define (vector-for-each proc vec . vecs)
  (cond
    ((null? vecs)
     (let ((len (vector-length vec)))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            (void)
                            (begin
                              (proc (vector-ref vec i))
                              (loop (+ i 1)))))))
         (loop 0))))
    ((null? (cdr vecs))
     (let* ((vec2 (car vecs))
            (len (min (vector-length vec) (vector-length vec2))))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            (void)
                            (begin
                              (proc (vector-ref vec i) (vector-ref vec2 i))
                              (loop (+ i 1)))))))
         (loop 0))))
    ((null? (cddr vecs))
     (let* ((vec2 (car vecs))
            (vec3 (cadr vecs))
            (len (min (vector-length vec) (min (vector-length vec2) (vector-length vec3)))))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            (void)
                            (begin
                              (proc (vector-ref vec i) (vector-ref vec2 i) (vector-ref vec3 i))
                              (loop (+ i 1)))))))
         (loop 0))))
    (else
     (let* ((all-vecs (cons vec vecs))
            (lengths (map vector-length all-vecs))
            (len (apply min lengths)))
       (letrec ((loop (lambda (i)
                        (if (= i len)
                            (void)
                            (begin
                              (apply proc (map (lambda (v) (vector-ref v i)) all-vecs))
                              (loop (+ i 1)))))))
         (loop 0))))))

;; List-String utilities
(define (string->list str . args)
  (let* ((len (string-length str))
         (start (if (null? args) 0 (car args)))
         (end (if (or (null? args) (null? (cdr args))) len (cadr args))))
    (letrec ((loop (lambda (i acc)
                     (if (< i start)
                         acc
                         (loop (- i 1) (cons (string-ref str i) acc))))))
      (loop (- end 1) '()))))

(define (list->string lst)
  (let* ((len (length lst))
         (bv (make-bytevector len)))
    (letrec ((loop (lambda (curr i)
                     (if (null? curr)
                         (%bytevector-slice->string bv 0 len)
                         (begin
                           (bytevector-u8-set! bv i (char->integer (car curr)))
                           (loop (cdr curr) (+ i 1)))))))
      (loop lst 0))))

(define (string-copy str . args)
  (let* ((len (string-length str))
         (start (if (null? args) 0 (car args)))
         (end (if (or (null? args) (null? (cdr args))) len (cadr args))))
    (substring str start end)))

(define (substring str start end)
  (%bytevector-slice->string str start end))

(define (make-string k . opt-char)
  (let* ((c (if (null? opt-char) 32 (char->integer (car opt-char))))
         (bv (make-bytevector k c)))
    (%bytevector-slice->string bv 0 k)))

(define (string-copy! to at from . opt-args)
  (let* ((from-len (string-length from))
         (start (if (null? opt-args) 0 (car opt-args)))
         (end (if (or (null? opt-args) (null? (cdr opt-args))) from-len (cadr opt-args))))
    (%bytevector-copy! to at from start end)))

(define (string-append . args)
  (cond
    ((null? args) "")
    ((null? (cdr args)) (car args))
    ((null? (cddr args)) (%string-append (car args) (cadr args)))
    (else
     (let loop ((curr (car args)) (rest (cdr args)))
       (if (null? rest)
           curr
           (loop (%string-append curr (car rest)) (cdr rest)))))))

(define (string-ref-int str idx)
  (string-ref-int str idx))

(define (string-ref str idx)
  (integer->char (string-ref-int str idx)))

(define (string-set-int! str idx val)
  (string-set-int! str idx val))

(define (string-set! str idx char-val)
  (string-set-int! str idx (char->integer char-val)))

(define (flonum->string x)
  (if (fl< x 0.0)
      (string-append "-" (flonum->string (fl- 0.0 x)))
      (let* ((int-part (flonum->integer x))
             (frac-part (fl- x (integer->flonum int-part))))
        (letrec ((frac->string (lambda (f depth)
                                 (if (or (fl= f 0.0) (>= depth 10))
                                     ""
                                     (let* ((mult (fl* f 10.0))
                                            (digit (flonum->integer mult))
                                            (next-frac (fl- mult (integer->flonum digit))))
                                       (string-append (number->string digit)
                                                      (frac->string next-frac (+ depth 1))))))))
          (let ((frac-str (frac->string frac-part 0)))
            (string-append (number->string int-part)
                           (string-append "." (if (string=? frac-str "") "0" frac-str))))))))

(define (write-char-int code port)
  (write-char (integer->char code) port))

(define (string . chars)
  (list->string chars))

(define (expt base power)
  (cond
    ((zero? power) 1)
    ((integer? power)
     (if (< power 0)
         (/ 1 (expt base (- power)))
         (letrec ((loop (lambda (b p acc)
                          (cond
                            ((= p 0) acc)
                            ((even? p) (loop (* b b) (quotient p 2) acc))
                            (else (loop (* b b) (quotient p 2) (* acc b)))))))
           (loop base power 1))))
    (else
     (let ((fl-base (if (flonum? base) base (integer->flonum base)))
           (fl-power (if (flonum? power) power (integer->flonum power))))
       (%exp (fl* fl-power (%log fl-base)))))))
;; ASCII Character operations
(define (char? x) (char? x))
(define (char->integer c) (char->integer c))
(define (integer->char n) (integer->char n))

(define (char=? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (= (char->integer prev) (char->integer curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (= (char->integer c1) (char->integer c2))
        (loop c1 c2 rest))))

(define (char<? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (< (char->integer prev) (char->integer curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (< (char->integer c1) (char->integer c2))
        (loop c1 c2 rest))))

(define (char>? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (> (char->integer prev) (char->integer curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (> (char->integer c1) (char->integer c2))
        (loop c1 c2 rest))))

(define (char<=? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (<= (char->integer prev) (char->integer curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (<= (char->integer c1) (char->integer c2))
        (loop c1 c2 rest))))

(define (char>=? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (>= (char->integer prev) (char->integer curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (>= (char->integer c1) (char->integer c2))
        (loop c1 c2 rest))))

(define (char-alphabetic? c)
  (let ((val (char->integer c)))
    (or (and (>= val 65) (<= val 90))
        (and (>= val 97) (<= val 122)))))

(define (char-numeric? c)
  (let ((val (char->integer c)))
    (and (>= val 48) (<= val 57))))

(define (char-whitespace? c)
  (let ((val (char->integer c)))
    (or (= val 32)  ; space
        (= val 9)   ; tab
        (= val 10)  ; newline
        (= val 13)  ; carriage return
        (= val 12)))) ; page

(define (char-upper-case? c)
  (let ((val (char->integer c)))
    (and (>= val 65) (<= val 90))))

(define (char-lower-case? c)
  (let ((val (char->integer c)))
    (and (>= val 97) (<= val 122))))

(define (char-upcase c)
  (let ((val (char->integer c)))
    (if (and (>= val 97) (<= val 122))
        (integer->char (- val 32))
        c)))

(define (char-downcase c)
  (let ((val (char->integer c)))
    (if (and (>= val 65) (<= val 90))
        (integer->char (+ val 32))
        c)))

(define (char-ci=? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (char=? (char-downcase prev) (char-downcase curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (char=? (char-downcase c1) (char-downcase c2))
        (loop c1 c2 rest))))

(define (char-ci<? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (char<? (char-downcase prev) (char-downcase curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (char<? (char-downcase c1) (char-downcase c2))
        (loop c1 c2 rest))))

(define (char-ci>? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (char>? (char-downcase prev) (char-downcase curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (char>? (char-downcase c1) (char-downcase c2))
        (loop c1 c2 rest))))

(define (char-ci<=? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (char<=? (char-downcase prev) (char-downcase curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (char<=? (char-downcase c1) (char-downcase c2))
        (loop c1 c2 rest))))

(define (char-ci>=? c1 c2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (char>=? (char-downcase prev) (char-downcase curr))
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (char>=? (char-downcase c1) (char-downcase c2))
        (loop c1 c2 rest))))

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
        (apply consumer (cdr res))
        (consumer res))))


(define (dynamic-wind before thunk after)
  (before)
  (let ((prev (sys-get-active-winds)))
    (sys-set-active-winds! (cons (cons before after) prev))
    (let ((res (thunk)))
      (sys-set-active-winds! prev)
      (after)
      res)))


(define (sys-rewind-winds current target)
  (cond
    ((eq? current target) #f)
    ((null? current)
     (sys-rewind-winds '() (cdr target))
     ((car (car target))))
    ((memq (car current) target)
     (sys-rewind-winds current (cdr target))
     ((car (car target))))
    (else
     ((cdr (car current)))
     (sys-rewind-winds (cdr current) target))))



(define (make-parameter init . opt)
  (let ((converter (if (null? opt) (lambda (x) x) (car opt))))
    (let ((cell (cons (converter init) '())))
      (lambda val
        (if (null? val)
            (car cell)
            (let ((new-val (converter (car val))))
              (set-car! cell new-val)
              new-val))))))

(define (logand a b) (%and a b))
(define (logior a b) (%or a b))
(define (logxor a b) (%xor a b))
(define (lognot a) (%not a))
(define (ash a b) (%ashift a b))

(define (values . xs)
  (cond
    ((null? xs)
     (list 'values-tuple))
    ((null? (cdr xs))
     (car xs))
    (else
     (cons 'values-tuple xs))))

(define (round x)
  (cond
    ((integer? x) x)
    ((rational? x)
     (let* ((n (numerator x))
            (d (denominator x))
            (q (quotient n d))
            (r (remainder n d)))
       (let ((two-r (* 2 (abs r))))
         (cond
           ((< two-r d) q)
           ((> two-r d) (if (> n 0) (+ q 1) (- q 1)))
           (else ;; exactly half: round to even
            (if (even? q) q (if (> n 0) (+ q 1) (- q 1))))))))
    ((flonum? x)
     (if (fl< x 0.0)
         (fl- 0.0 (round (fl- 0.0 x)))
         (let* ((floor-x (integer->flonum (flonum->integer x)))
                (diff (fl- x floor-x)))
           (cond
             ((fl< diff 0.5) floor-x)
             ((fl> diff 0.5) (fl+ floor-x 1.0))
             (else ;; exactly half: round to even
              (let ((int-q (flonum->integer floor-x)))
                (if (even? int-q) floor-x (fl+ floor-x 1.0))))))))
    (else (error "round: expects a real number" x))))

(define (string->number str . opt-radix)
  (let ((radix (if (null? opt-radix) 10 (car opt-radix)))
        (len (string-length str)))
    (if (= len 0)
        #f
        (letrec ((char->digit (lambda (c)
                                (cond
                                  ((and (>= c 48) (<= c 57)) (- c 48))
                                  ((and (>= c 97) (<= c 122)) (+ 10 (- c 97)))
                                  ((and (>= c 65) (<= c 90)) (+ 10 (- c 65)))
                                  (else 999))))
                 (parse-float (lambda (i acc power sign)
                                (if (= i len)
                                    (* (/ acc power) sign)
                                    (let ((c (string-ref-int str i)))
                                      (if (and (>= c 48) (<= c 57))
                                          (parse-float (+ i 1) (+ (* acc 10) (- c 48)) (* power 10) sign)
                                          #f)))))
                 (parse-int (lambda (i acc sign)
                              (if (= i len)
                                  (* acc sign)
                                  (let ((c (string-ref-int str i)))
                                    (cond
                                      ((and (= c 45) (= i 0))
                                       (parse-int (+ i 1) acc -1))
                                      ((and (= c 43) (= i 0))
                                       (parse-int (+ i 1) acc 1))
                                      ((and (= c 46) (= radix 10))
                                       (parse-float (+ i 1) (integer->flonum acc) 1.0 (integer->flonum sign)))
                                      (else
                                       (let ((d (char->digit c)))
                                         (if (< d radix)
                                             (parse-int (+ i 1) (+ (* acc radix) d) sign)
                                             #f)))))))))
          (parse-int 0 0 1)))))

(define (exact-integer? x)
  (and (integer? x) (exact? x)))

(define (square x) (* x x))

(define (truncate x)
  (cond
    ((integer? x) x)
    ((rational? x) (quotient (numerator x) (denominator x)))
    ((flonum? x) (integer->flonum (flonum->integer x)))
    (else (error "truncate: expects a real number" x))))

(define (floor x)
  (cond
    ((integer? x) x)
    ((rational? x)
     (let* ((n (numerator x))
            (d (denominator x))
            (q (quotient n d))
            (r (remainder n d)))
       (if (and (< n 0) (not (= r 0)))
           (- q 1)
           q)))
    ((flonum? x)
     (let ((int-v (flonum->integer x)))
       (if (and (fl< x 0.0) (not (fl= x (integer->flonum int-v))))
           (integer->flonum (- int-v 1))
           (integer->flonum int-v))))
    (else (error "floor: expects a real number" x))))

(define (ceiling x)
  (cond
    ((integer? x) x)
    ((rational? x)
     (let* ((n (numerator x))
            (d (denominator x))
            (q (quotient n d))
            (r (remainder n d)))
       (if (and (> n 0) (not (= r 0)))
           (+ q 1)
           q)))
    ((flonum? x)
     (let ((int-v (flonum->integer x)))
       (if (and (fl> x 0.0) (not (fl= x (integer->flonum int-v))))
           (integer->flonum (+ int-v 1))
           (integer->flonum int-v))))
    (else (error "ceiling: expects a real number" x))))

(define (integer-length n)
  (if (and (integer? n) (>= n 0))
      (if (= n 0)
          0
          (letrec ((loop (lambda (x len)
                           (if (<= x 0)
                               len
                               (if (<= x 4294967295)
                                   (letrec ((l2 (lambda (v c)
                                                  (if (= v 0) c (l2 (quotient v 2) (+ c 1))))))
                                     (l2 x len))
                                   (loop (quotient x 4294967296) (+ len 32)))))))
            (loop n 0)))
      (if (integer? n)
          (integer-length (- n))
          (error "integer-length: expects an integer" n))))

(define (exact-integer-sqrt k)
  (if (and (integer? k) (>= k 0))
      (cond
        ((= k 0) (values 0 0))
        ((< k 4) (values 1 (- k 1)))
        (else
         (let* ((len (integer-length k))
                (half-len (quotient (+ len 1) 2))
                (x0 (expt 2 half-len)))
           (letrec ((newton (lambda (x)
                              (let ((next (quotient (+ x (quotient k x)) 2)))
                                (if (< next x)
                                    (newton next)
                                    x)))))
             (let* ((s (newton x0))
                    (r (- k (* s s))))
               (values s r))))))
      (error "exact-integer-sqrt: expects non-negative integer" k)))

(define (string-ci-compare s1 s2)
  (let ((len1 (string-length s1))
        (len2 (string-length s2)))
    (let ((min-len (min len1 len2)))
      (letrec ((loop (lambda (i)
                       (if (= i min-len)
                           (- len1 len2)
                           (let ((c1 (char->integer (char-downcase (string-ref s1 i))))
                                 (c2 (char->integer (char-downcase (string-ref s2 i)))))
                             (if (= c1 c2)
                                 (loop (+ i 1))
                                 (- c1 c2)))))))
        (loop 0)))))

(define (string-ci=? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (= (string-ci-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (= (string-ci-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string-ci<? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (< (string-ci-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (< (string-ci-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string-ci>? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (> (string-ci-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (> (string-ci-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string-ci<=? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (<= (string-ci-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (<= (string-ci-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (string-ci>=? s1 s2 . rest)
  (letrec ((loop (lambda (prev curr rs)
                   (if (>= (string-ci-compare prev curr) 0)
                       (if (null? rs) #t (loop curr (car rs) (cdr rs)))
                       #f))))
    (if (null? rest)
        (>= (string-ci-compare s1 s2) 0)
        (loop s1 s2 rest))))

(define (utf8->string bv . opt)
  (let* ((len (bytevector-length bv))
         (start (if (null? opt) 0 (car opt)))
         (end (if (or (null? opt) (null? (cdr opt))) len (cadr opt))))
    (%bytevector-slice->string bv start end)))

(define (string->utf8 str . opt)
  (let* ((len (string-length str))
         (start (if (null? opt) 0 (car opt)))
         (end (if (or (null? opt) (null? (cdr opt))) len (cadr opt)))
         (size (- end start))
         (bv (make-bytevector size)))
    (letrec ((loop (lambda (i)
                     (if (= i size)
                         bv
                         (begin
                           (bytevector-u8-set! bv i (char->integer (string-ref str (+ start i))))
                           (loop (+ i 1)))))))
      (loop 0))))

(define (build-apply-args args)
  (if (null? args)
      '()
      (if (null? (cdr args))
          (car args)
          (cons (car args) (build-apply-args (cdr args))))))

(define (apply proc . args)
  (let ((all-args (build-apply-args args)))
    (if (null? all-args)
        (proc)
        (let ((a1 (car all-args)) (r1 (cdr all-args)))
          (if (null? r1)
              (proc a1)
              (let ((a2 (car r1)) (r2 (cdr r1)))
                (if (null? r2)
                    (proc a1 a2)
                    (let ((a3 (car r2)) (r3 (cdr r2)))
                      (if (null? r3)
                          (proc a1 a2 a3)
                          (let ((a4 (car r3)) (r4 (cdr r3)))
                            (if (null? r4)
                                (proc a1 a2 a3 a4)
                                (let ((a5 (car r4)) (r5 (cdr r4)))
                                  (if (null? r5)
                                      (proc a1 a2 a3 a4 a5)
                                      (let ((a6 (car r5)) (r6 (cdr r5)))
                                        (if (null? r6)
                                            (proc a1 a2 a3 a4 a5 a6)
                                            (let ((a7 (car r6)) (r7 (cdr r6)))
                                              (if (null? r7)
                                                  (proc a1 a2 a3 a4 a5 a6 a7)
                                                  (let ((a8 (car r7)) (r8 (cdr r7)))
                                                    (if (null? r8)
                                                        (proc a1 a2 a3 a4 a5 a6 a7 a8)
                                                        (let ((a9 (car r8)) (r9 (cdr r8)))
                                                          (if (null? r9)
                                                              (proc a1 a2 a3 a4 a5 a6 a7 a8 a9)
                                                              (let ((a10 (car r9)) (r10 (cdr r9)))
                                                                (if (null? r10)
                                                                    (proc a1 a2 a3 a4 a5 a6 a7 a8 a9 a10)
                                                                    (let ((a11 (car r10)) (r11 (cdr r10)))
                                                                      (if (null? r11)
                                                                          (proc a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11)
                                                                          (let ((a12 (car r11)) (r12 (cdr r11)))
                                                                            (if (null? r12)
                                                                                (proc a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12)
                                                                                (let ((a13 (car r12)) (r13 (cdr r12)))
                                                                                  (if (null? r13)
                                                                                      (proc a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13)
                                                                                      (let ((a14 (car r13)) (r14 (cdr r13)))
                                                                                        (if (null? r14)
                                                                                            (proc a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14)
                                                                                            (let ((a15 (car r14)) (r15 (cdr r14)))
                                                                                              (if (null? r15)
                                                                                                  (proc a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15)
                                                                                                  (let ((a16 (car r15)) (r16 (cdr r15)))
                                                                                                    (if (null? r16)
                                                                                                        (proc a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16)
                                                                                                        (error "apply: argument count exceeds maximum supported apply arity (16)" (length all-args)))))))))))))))))))))))))))))))))))))




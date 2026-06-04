(import (scheme base)
        (scheme write))

(define-syntax time
  (syntax-rules ()
    ((time expr)
     (let ((res expr))
       (display "Benchmark Result: ")
       (write res)
       (newline)
       res))))

(define pg-alist '())
(define (put sym d what)
  (set! pg-alist (cons (cons sym what) pg-alist)))
(define (get sym d)
  (let ((found (assq sym pg-alist)))
    (if found
        (cdr found)
        #f)))

(define (dderiv-aux a)
  (list '/ (dderiv a) a))
 
(define (f+dderiv a)
  (cons '+ (map dderiv a)))
 
(define (f-dderiv a)
  (cons '- (map dderiv a)))
 
(define (*dderiv a)
  (list '* (cons '* a)
        (cons '+ (map dderiv-aux a))))
 
(define (/dderiv a)
  (list '-
        (list '/
              (dderiv (car a))
              (cadr a))
        (list '/
              (car a)
              (list '*
                    (cadr a)
                    (cadr a)
                    (dderiv (cadr a))))))
 
(define (dderiv a)
  (cond
    ((not (pair? a))
     (cond ((eq? a 'x) 1) (else 0)))
    (else (let ((dderiv (get (car a) 'dderiv)))
         (cond (dderiv (dderiv (cdr a)))
               (else 'error))))))
 
(define (run)
  (do ((i 0 (+ i 1)))
      ((= i 5000))
    (dderiv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (dderiv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (dderiv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (dderiv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (dderiv '(+ (* 3 x x) (* a x x) (* b x) 5))))
 
(put '+ 'dderiv f+dderiv)    ; install procedure on the property list
 
(put '- 'dderiv f-dderiv)    ; install procedure on the property list
 
(put '* 'dderiv *dderiv)    ; install procedure on the property list
 
(put '/ 'dderiv /dderiv)    ; install procedure on the property list
 
;;; call:  (run)
 
(time (run))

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

(define (deriv-aux a) (list '/ (deriv a) a))
 
(define (deriv a)
  (cond
    ((not (pair? a))
     (cond ((eq? a 'x) 1) (else 0)))
    ((eq? (car a) '+)
     (cons '+ (map (lambda (x) (deriv x)) (cdr a))))
    ((eq? (car a) '-)
     (cons '- (map (lambda (x) (deriv x)) (cdr a))))
    ((eq? (car a) '*)
     (list '*
           a
           (cons '+ (map (lambda (x) (deriv-aux x)) (cdr a)))))
    ((eq? (car a) '/)
     (list '-
           (list '/
                 (deriv (cadr a))
                 (caddr a))
           (list '/
                 (cadr a)
                 (list '*
                       (caddr a)
                       (caddr a)
                       (deriv (caddr a))))))
    (else 'error)))
 
(define (run)
  (do ((i 0 (+ i 1)))
      ((= i 50000) #t)
    (deriv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (deriv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (deriv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (deriv '(+ (* 3 x x) (* a x x) (* b x) 5))
    (deriv '(+ (* 3 x x) (* a x x) (* b x) 5))))

(time (run))

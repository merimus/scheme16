(import (scheme base) (scheme file) (scheme read) (scheme write))

(define (check expr path)
  (cond ((pair? expr)
         (if (memq (car expr) '(let letrec lambda))
             (if (< (length expr) 3)
                 (begin
                   (display "INVALID LENGTH AT: ")
                   (write path)
                   (newline)
                   (write expr)
                   (newline)
                   (newline))
                 #t)
             #t)
         (let ((loop (lambda (loop ls idx)
                       (if (null? ls)
                           #t
                           (begin
                             (check (car ls) (append path (list idx)))
                             (loop loop (cdr ls) (+ idx 1)))))))
           (loop loop expr 0)))
        (else #t)))

(let ((datum (with-input-from-file "build/compiler-expanded.scm" read)))
  (check datum '()))

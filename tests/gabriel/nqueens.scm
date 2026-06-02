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

(define (delete x l)
  (cond ((null? l) '())
        ((eqv? x (car l)) (cdr l))
        (else (cons (car l) (delete x (cdr l))))))

(define (nqueens n)
  (letrec ((one-to (lambda (n)
                     (letrec ((loop (lambda (i l)
                                      (if (= i 0) l (loop (- i 1) (cons i l))))))
                       (loop n '()))))
           (try (lambda (active-queens left-diags right-diags)
                  (if (null? active-queens)
                      1
                      (letrec ((loop (lambda (queens sum)
                                       (if (null? queens)
                                           sum
                                           (let ((q (car queens)))
                                             (if (and (not (member q left-diags))
                                                      (not (member q right-diags)))
                                                 (loop (cdr queens)
                                                       (+ sum
                                                          (try (delete q active-queens)
                                                               (cons (- q 1) (map (lambda (x) (- x 1)) left-diags))
                                                               (cons (+ q 1) (map (lambda (x) (+ x 1)) right-diags))))
                                                       )
                                                 (loop (cdr queens)
                                                       sum)))))))
                        (loop active-queens 0))))))
    (try (one-to n) '() '())))

(time (let loop ((n 1000) (v 0))
        (if (zero? n)
            v
            (loop (- n 1) (nqueens 8)))))

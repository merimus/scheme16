(import (scheme base) (scheme write))

(display "Starting auto-dc-escape test...") (newline)
(define escaped-k #f)
(define invoked? #f)

(define (capture-it)
  (call/cc
   (lambda (k)
     (set! escaped-k k)
     #t)))

(capture-it)
(if (not invoked?)
    (begin
      (set! invoked? #t)
      (display "Invoking escaping call/cc...") (newline)
      (escaped-k 100))
    (begin
      (display "Returned from escape!") (newline)))

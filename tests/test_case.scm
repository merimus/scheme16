(import (scheme base) (scheme write))

(define (test x)
  (case x
    ((rparen period splicing comma backquote quote lparen vecstart boolean number character string id)
     (display "MATCHED\n"))
    (else
     (display "FAILED\n"))))

(test 'string)
(flush-output-port (current-output-port))

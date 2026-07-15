(import (scheme base)
        (scheme write)
        (srfi 8))

(define (test-two-values)
  (values 10 20))

(define (test-three-values)
  (values 'a 'b 'c))

(define (main)
  (receive (a b) (test-two-values)
    (if (and (= a 10) (= b 20))
        (write-string "PASS: srfi-8 fixed receive\n")
        (error "FAIL: srfi-8 fixed receive" (list a b))))

  (receive (first . rest) (test-three-values)
    (if (and (eq? first 'a) (equal? rest '(b c)))
        (write-string "PASS: srfi-8 rest receive\n")
        (error "FAIL: srfi-8 rest receive" (list first rest))))

  (receive all (test-three-values)
    (if (equal? all '(a b c))
        (write-string "PASS: srfi-8 single variable receive\n")
        (error "FAIL: srfi-8 single variable receive" all))))

(main)

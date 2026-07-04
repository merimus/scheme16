(import (scheme base) (scheme inexact) (scheme write))

(let ((res 0.0)
      (out 0.0))
  (display "eq?: ") (write (eq? res out)) (newline)
  (display "eqv?: ") (write (eqv? res out)) (newline)
  (display "equal?: ") (write (equal? res out)) (newline)
  (display "fl=: ") (write (fl= res out)) (newline))

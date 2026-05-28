(import (scheme base)
        (scheme read)
        (scheme write)
        (macro))

(define (main args)
  (let ((datum (read)))
    (write (macro-expand datum))
    (newline)
    0))

(main '())

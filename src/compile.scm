(import (scheme base)
        (scheme read)
        (macro)
        (parse)
        (codegen))

(define (void) #f)

(define (main args)
  (let ((datum (read)))
    (let ((ast (parse (macro-expand datum))))
      (codegen ast (current-output-port))
      (void))))

(main '())

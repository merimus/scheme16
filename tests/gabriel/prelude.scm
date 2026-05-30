;;; Scheme16 Gabriel Benchmark Prelude

(define-syntax time
  (syntax-rules ()
    ((time expr)
     (let ((res expr))
       (display "Benchmark Result: ")
       (write res)
       (newline)
       res))))

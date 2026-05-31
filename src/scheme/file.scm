(define (call-with-input-file string proc)
  (let ((p (open-input-file string)))
    (let ((res (proc p)))
      (close-input-port p)
      res)))

(define (call-with-output-file string proc)
  (let ((p (open-output-file string)))
    (let ((res (proc p)))
      (close-output-port p)
      res)))

(define (with-input-from-file string thunk)
  (error 'with-input-from-file_not_implemented '()))

(define (with-output-to-file string thunk)
  (error 'with-output-to-file_not_implemented '()))

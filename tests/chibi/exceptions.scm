(test-begin "exceptions")

(define err (make-error-object "Out of bounds" '(10 20)))

(test-assert (error-object? err))
(test-equal "Out of bounds" (error-object-message err))
(test-equal '(10 20) (error-object-irritants err))

;; Dynamic exception flow
(define caught (list #f))

(with-exception-handler
  (lambda (ex)
    (set-car! caught ex)
    99)
  (lambda ()
    (raise err)))

(test-assert (error-object? (car caught)))
(test-equal "Out of bounds" (error-object-message (car caught)))

(test-end)

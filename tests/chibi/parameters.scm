(test-begin "parameters")

(define p (make-parameter 10))
(define q (make-parameter 20 (lambda (x) (+ x 0))))

(test-equal 10 (p))
(test-equal 20 (q))

(p 99)
(test-equal 99 (p))

(parameterize ((p 50)
               (q 100))
  (test-equal 50 (p))
  (test-equal 100 (q))
  (p 60)
  (test-equal 60 (p)))

(test-equal 99 (p))
(test-equal 20 (q))

;; Test nested
(parameterize ((p 5))
  (parameterize ((p 6))
    (test-equal 6 (p)))
  (test-equal 5 (p)))

(test-equal 99 (p))

(test-end)

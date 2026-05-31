(test-begin "lazy evaluation")

(define cell (cons 0 '()))
(define p
  (delay
    (begin
      (set-car! cell (+ (car cell) 1))
      (car cell))))

(test-assert (promise? p))
(test-equal 0 (car cell)) ; Promise is not forced yet!

(test-equal 1 (force p))
(test-equal 1 (car cell))

(test-equal 1 (force p)) ; Caching: should not re-evaluate!
(test-equal 1 (car cell))

;; Testing delay-force
(define (lazy-sum n acc)
  (if (= n 0)
      (delay acc)
      (delay-force (lazy-sum (- n 1) (+ acc n)))))

(test-equal 15 (force (lazy-sum 5 0)))

(test-end)

(import (scheme base)
        (scheme write)
        (srfi 1)
        (srfi 26))

(define (add3 a b c)
  (+ a (+ b c)))

(define (make-custom-list . args)
  args)

(define (main)
  ;; 1. Fixed slot cut specialization
  (let ((add10 (cut + 10 <>)))
    (if (= (add10 5) 15)
        (write-string "PASS: cut fixed slot 1\n")
        (error "FAIL: cut fixed slot 1")))

  ;; 2. Multi slot cut specialization
  (let ((add-a-b (cut add3 <> <> 100)))
    (if (= (add-a-b 5 15) 120)
        (write-string "PASS: cut fixed slot 2\n")
        (error "FAIL: cut fixed slot 2")))

  ;; 3. Rest slot specialization
  (let ((my-list (cut make-custom-list 1 2 <...>)))
    (if (equal? (my-list 3 4 5) '(1 2 3 4 5))
        (write-string "PASS: cut rest slots\n")
        (error "FAIL: cut rest slots")))

  ;; 4. Cute specialization evaluation timing
  (let ((counter 0))
    (let ((get-inc! (lambda () (set! counter (+ counter 1)) counter)))
      (let ((c (cute + (get-inc!) <>)))
        (if (= counter 1)
            (begin
              (if (and (= (c 10) 11) (= (c 20) 21))
                  (write-string "PASS: cute evaluation timing\n")
                  (error "FAIL: cute call result")))
            (error "FAIL: cute initial evaluation count" counter))))))

(main)

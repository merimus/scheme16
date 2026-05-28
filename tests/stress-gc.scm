(letrec ((make-list (lambda (size)
                      (if (= size 0)
                          '()
                          (cons size (make-list (- size 1))))))
         (loop (lambda (n dummy)
                 (if (= n 0)
                     79
                     (loop (- n 1) (make-list 30))))))
  (loop 100 0))

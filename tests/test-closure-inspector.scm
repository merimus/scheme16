(import (scheme base)
        (scheme write))

(let ((x 42) (y 100))
  (let ((f (lambda () (+ x y))))
    (trigger-stackmap-dump)
    (write f)))

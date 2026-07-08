(import (scheme base) (scheme write))

(let ((p (cons 1 2)))
  (let ((addr (%object-address p)))
    (if (and (integer? addr) (> addr 0))
        (begin
          (write addr)
          (newline))
        (begin
          (write 'fail)
          (newline)))))

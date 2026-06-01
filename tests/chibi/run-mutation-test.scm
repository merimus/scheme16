(import (scheme base) (scheme write))

(let ((x 10))
  (let ((y 20))
    (set! x (+ x y))
    (display x)
    (newline)))

(define-library (scheme complex)
  (export
    make-rectangular make-polar
    real-part imag-part
    magnitude angle)
  (import (scheme base) (scheme inexact))
  (begin
    (define (make-rectangular real imag)
      (allocate-complex real imag))

    (define (make-polar r theta)
      (let ((x (* r (cos theta)))
            (y (* r (sin theta))))
        (make-rectangular x y)))

    (define (magnitude z)
      (let ((x (real-part z))
            (y (imag-part z)))
        (sqrt (+ (* x x) (* y y)))))

    (define (angle z)
      (let ((x (real-part z))
            (y (imag-part z)))
        (atan y x)))))

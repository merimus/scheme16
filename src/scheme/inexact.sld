(define-library (scheme inexact)
  (export
    sin cos tan asin acos atan
    log exp sqrt
    nan? infinite? finite?)
  (import (scheme base))
  (begin
    (define (coerce-to-inexact x)
      (if (flonum? x) x (integer->flonum x)))

    (define (sin x) (%sin (coerce-to-inexact x)))
    (define (cos x) (%cos (coerce-to-inexact x)))
    (define (tan x) (%tan (coerce-to-inexact x)))
    (define (asin x) (%asin (coerce-to-inexact x)))
    (define (acos x) (%acos (coerce-to-inexact x)))
    
    (define (atan x . y)
      (if (null? y)
          (%atan (coerce-to-inexact x))
          (%atan2 (coerce-to-inexact x) (coerce-to-inexact (car y)))))

    (define (log x) (%log (coerce-to-inexact x)))
    (define (exp x) (%exp (coerce-to-inexact x)))
    (define (sqrt x) (%sqrt (coerce-to-inexact x)))
    
    (define (nan? x) (%nan? x))
    (define (infinite? x) (%infinite? x))
    (define (finite? x) (%finite? x))))

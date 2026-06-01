(define-library (codegen stackmap)
  (export div-8
          calculate-stackmap-local-count
          calculate-stackmap-arg-count)
  (import (scheme base))
  (begin
    (define (div-8 val)
      (quotient (if (< val 0) (- 0 val) val) 8))

    (define (calculate-stackmap-local-count current-frame-size-in-words-box)
      (car current-frame-size-in-words-box))

    (define (calculate-stackmap-arg-count si excess-args current-frame-size-in-words-box)
      (let* ((F (car current-frame-size-in-words-box))
             (occupied (- (div-8 si) 1))
             (outer-args (- occupied F)))
        (+ (if (< 0 outer-args) outer-args 0)
           excess-args)))
  ))

(define-library (codegen stackmap)
  (export div-8
          calculate-stackmap-local-count
          calculate-stackmap-arg-count
          validate-stackmap-invariants
          register-stackmap!)
  (import (scheme base))
  (begin
    (define (div-8 val)
      (quotient (if (< val 0) (- 0 val) val) 8))

    (define (calculate-stackmap-local-count current-frame-size-in-words-box)
      (- (car current-frame-size-in-words-box)
         (if (null? (cdr current-frame-size-in-words-box))
             0
             (cadr current-frame-size-in-words-box))))

    (define (calculate-stackmap-arg-count si excess-args current-frame-size-in-words-box)
      (let* ((F (car current-frame-size-in-words-box))
             (var-count (if (or (null? (cdr current-frame-size-in-words-box))
                                (null? (cdr (cdr current-frame-size-in-words-box))))
                            0
                            (car (cdr (cdr current-frame-size-in-words-box)))))
             (occupied (- (div-8 si) 1))
             (outer-args (- occupied F var-count)))
        (+ (if (< 0 outer-args) outer-args 0)
           excess-args)))

    (define (validate-stackmap-invariants label local-count frame-size-in-words arg-count)
      (cond
        ((not (symbol? label))
         (error 'stackmap_invariant_violation "label must be a symbol" label))
        ((not (integer? local-count))
         (error 'stackmap_invariant_violation "local-count must be an integer" local-count))
        ((not (integer? frame-size-in-words))
         (error 'stackmap_invariant_violation "frame-size-in-words must be an integer" frame-size-in-words))
        ((not (integer? arg-count))
         (error 'stackmap_invariant_violation "arg-count must be an integer" arg-count))
        ((< local-count 0)
         (error 'stackmap_invariant_violation "local-count must be non-negative" local-count))
        ((< frame-size-in-words 0)
         (error 'stackmap_invariant_violation "frame-size-in-words must be non-negative" frame-size-in-words))
        ((< arg-count 0)
         (error 'stackmap_invariant_violation "arg-count must be non-negative" arg-count))
        ((> local-count frame-size-in-words)
         (error 'stackmap_invariant_violation "local-count cannot exceed frame-size-in-words" (list local-count frame-size-in-words)))
        (else #t)))

    (define (register-stackmap! stackmaps-box label local-count frame-size-in-words arg-count)
      (validate-stackmap-invariants label local-count frame-size-in-words arg-count)
      (set-car! stackmaps-box (cons (list label local-count frame-size-in-words arg-count) (car stackmaps-box))))
  ))

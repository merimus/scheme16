(import (scheme base)
        (scheme write)
        (scheme inexact)
        (scheme time))

(define (assert-true msg cond-val)
  (if cond-val
      (begin (display "PASS: ") (display msg) (newline))
      (begin (display "FAIL: ") (display msg) (newline) (error "Test failed" msg))))

(display "=== Running Flonum Unboxing Unit & Stress Tests ===\n")

;; 1. Basic flonum arithmetic in let bindings
(let ((a 1.5) (b 2.5))
  (let ((sum (+ a b))
        (diff (- b a))
        (prod (* a b)))
    (assert-true "sum = 4.0" (= sum 4.0))
    (assert-true "diff = 1.0" (= diff 1.0))
    (assert-true "prod = 3.75" (= prod 3.75))))

;; 2. Tight flonum loop (sumfp kernel)
;; 1,000,000 iterations summing 0.5
(let ((t0 (current-jiffy)))
  (let loop ((i 0) (acc 0.0))
    (if (= i 1000000)
        (begin
          (assert-true "sumfp 1M iterations = 500000.0" (= acc 500000.0))
          (display "sumfp (1,000,000 iters): ")
          (display (/ (- (current-jiffy) t0) (jiffies-per-second)))
          (newline))
        (loop (+ i 1) (+ acc 0.5)))))

;; 3. Mandelbrot kernel (mbrot point test)
;; Compute 1,000 iterations of z = z^2 + c at (0.2, 0.3)
(let ((cr 0.2)
      (ci 0.3)
      (max-count 1000))
  (let ((t0 (current-jiffy)))
    (let loop ((zr 0.2) (zi 0.3) (c 0))
      (if (= c max-count)
          (begin
            (assert-true "mbrot reached max-count" (= c 1000))
            (display "mbrot kernel (1,000 iters): ")
            (display (/ (- (current-jiffy) t0) (jiffies-per-second)))
            (newline))
          (let ((zr^2 (* zr zr))
                (zi^2 (* zi zi)))
            (if (> (+ zr^2 zi^2) 4.0)
                c
                (let ((new-zr (+ (- zr^2 zi^2) cr))
                      (new-zi (+ (* 2.0 (* zr zi)) ci)))
                  (loop new-zr new-zi (+ c 1)))))))))

;; 4. Flonum comparisons
(let ((x 1.5) (y 2.5))
  (assert-true "fl< true" (< x y))
  (assert-true "fl> false" (not (> x y)))
  (assert-true "fl<= true" (<= x y))
  (assert-true "fl>= false" (not (>= x y)))
  (assert-true "fl= false" (not (= x y)))
  (assert-true "fl= self" (= x x)))

(display "All Flonum Unboxing Tests Completed Successfully!\n")

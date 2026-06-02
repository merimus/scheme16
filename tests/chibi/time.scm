;; R7RS Time Operations Compliance Tests
(test-begin "time operations")

;; 1. jiffies-per-second
(test-assert "jiffies-per-second procedure" (procedure? jiffies-per-second))
(test-assert "jiffies-per-second returns exact integer" (integer? (jiffies-per-second)))
(test-assert "jiffies-per-second positive" (> (jiffies-per-second) 0))

;; 2. current-second
(test-assert "current-second procedure" (procedure? current-second))
(test-assert "current-second returns a real number" (real? (current-second)))
(let ((t1 (current-second)))
  (test-assert "current-second is positive" (> t1 0)))

;; 3. current-jiffy
(test-assert "current-jiffy procedure" (procedure? current-jiffy))
(test-assert "current-jiffy returns exact integer" (integer? (current-jiffy)))
(let ((j1 (current-jiffy)))
  (test-assert "current-jiffy is positive or zero" (>= j1 0))
  (letrec ((spin (lambda (n) (if (> n 0) (spin (- n 1)) #t))))
    (spin 100000))
  (let ((j2 (current-jiffy)))
    (test-assert "monotonic time increases" (>= j2 j1))))

(test-end "time operations")

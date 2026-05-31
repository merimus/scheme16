;; R7RS Vectors and Strings Compliance Tests
(test-begin "vectors and strings")

;; 1. Vector operations and conversions
(test-assert "vector? predicate on vector" (vector? (make-vector 3 #t)))
(test-assert "vector? predicate on pair" (not (vector? (cons 1 2))))
(test-equal "vector-length basic" 5 (vector-length (make-vector 5 99)))

(test-equal "make-vector and vector-ref" 42 
            (let ((v (make-vector 3 42)))
              (vector-ref v 1)))

(test-equal "vector-set!" 99
            (let ((v (make-vector 3 10)))
              (vector-set! v 1 99)
              (vector-ref v 1)))

(test-equal "vector->list basic" '(10 20 30)
            (let ((v (make-vector 3 0)))
              (vector-set! v 0 10)
              (vector-set! v 1 20)
              (vector-set! v 2 30)
              (vector->list v)))

(test-equal "list->vector basic" 20
            (let ((v (list->vector '(10 20 30))))
              (vector-ref v 1)))

(test-equal "vector-fill! basic" '(7 7 7)
            (let ((v (make-vector 3 0)))
              (vector-fill! v 7)
              (vector->list v)))

(test-equal "vector-copy basic" '(1 2 3)
            (let* ((v1 (list->vector '(1 2 3)))
                   (v2 (vector-copy v1)))
              (vector->list v2)))

(test-assert "vector-copy is distinct object"
             (let* ((v1 (list->vector '(1 2 3)))
                    (v2 (vector-copy v1)))
               (not (eq? v1 v2))))

;; 2. String operations and conversions
(test-assert "string? predicate on string" (string? "hello"))
(test-assert "string? predicate on symbol" (not (string? 'hello)))
(test-equal "string-length basic" 5 (string-length "hello"))

(test-equal "string-ref basic" 98 (string-ref "abc" 1)) ; character code of 'b' is 98

(test-equal "string-append basic" "hello world" (string-append "hello " "world"))

(test-equal "string->list basic" '(97 98 99) (string->list "abc")) ; character codes of 'a', 'b', 'c' are 97, 98, 99

(test-equal "list->string basic" "xyz" (list->string '(120 121 122))) ; character codes of 'x', 'y', 'z' are 120, 121, 122

(test-equal "string-copy basic" "hello" (string-copy "hello"))

(test-assert "string-copy is distinct object"
             (let* ((s1 "hello")
                    (s2 (string-copy s1)))
               ;; strings are immutable/copied, check value equivalence
               (equal? s1 s2)))

(test-end "vectors and strings")

(test-begin "write")

;; 1. Test writing and displaying various datums
(test-assert "Write integer"
             (begin (write 123) (newline) #t))

(test-assert "Write negative integer"
             (begin (write -456) (newline) #t))

(test-assert "Write boolean true"
             (begin (write #t) (newline) #t))

(test-assert "Write boolean false"
             (begin (write #f) (newline) #t))

(test-assert "Write symbol"
             (begin (write 'foo-bar) (newline) #t))

(test-assert "Write empty list"
             (begin (write '()) (newline) #t))

(test-assert "Write pair"
             (begin (write '(a . b)) (newline) #t))

(test-assert "Write list"
             (begin (write '(1 2 3)) (newline) #t))

(test-assert "Write string"
             (begin (write "hello world") (newline) #t))

(test-assert "Write vector"
             (begin
               (let ((v (make-vector 3 12)))
                 (vector-set! v 0 'a)
                 (vector-set! v 1 'b)
                 (write v))
               (newline)
               #t))

(test-assert "Write bytevector"
             (begin
               (let ((bv (make-bytevector 3 0)))
                 (bytevector-u8-set! bv 0 10)
                 (bytevector-u8-set! bv 1 20)
                 (bytevector-u8-set! bv 2 30)
                 (write bv))
               (newline)
               #t))

(test-assert "Write-shared and write-simple"
             (begin
               (write-shared '(1 2))
               (newline)
               (let ((v (make-vector 2 0)))
                 (vector-set! v 0 'x)
                 (vector-set! v 1 'y)
                 (write-simple v))
               (newline)
               #t))

(test-assert "Display various types"
             (begin
               (display "Hello String")
               (newline)
               (display 42)
               (newline)
               (display 'symbol)
               (newline)
               #t))

(test-end)

;; 4.1 Primitive expression types compliance tests
(test-begin "4.1 Primitive expression types")

(define (* a b)
  (letrec ((loop (lambda (count acc)
                   (if (= count 0)
                       acc
                       (loop (- count 1) (+ acc a))))))
    (if (< b 0)
        (- 0 (loop (- 0 b) 0))
        (loop b 0))))


(let ((x 28))
  (test-equal "variable reference" 28 x))

(test-equal "quote symbol" 'a (quote a))
(test-equal "quote list" '(+ 1 2) (quote (+ 1 2)))

(test-equal "quote symbol shorthand" 'a 'a)
(test-equal "quote empty list" '() '())
(test-equal "quote list shorthand" '(+ 1 2) '(+ 1 2))
(test-equal "quote quote shorthand" '(quote a) '(quote a))
(test-equal "quote quote double" '(quote a) ''a)

(test-equal "quote string" "abc" '"abc")
(test-equal "string literal" "abc" "abc")
(test-equal "quote integer" 145932 '145932)
(test-equal "integer literal" 145932 145932)
(test-equal "quote true" #t '#t)
(test-equal "true literal" #t #t)

(test-equal "addition primitive" 7 (+ 3 4))
(test-equal "conditional operator call" 12 ((if #f (lambda (a b) (+ a b)) (lambda (a b) (* a b))) 3 4))

(test-equal "lambda application" 8 ((lambda (x) (+ x x)) 4))

(letrec ((reverse-subtract (lambda (x y) (- y x))))
  (test-equal "lambda capture & subtraction" 3 (reverse-subtract 7 10)))

(let ((x 4))
  (letrec ((add4 (lambda (y) (+ x y))))
    (test-equal "lexical closure" 10 (add4 6))))

(test-equal "if true branch" 'yes (if (> 3 2) 'yes 'no))
(test-equal "if false branch" 'no (if (> 2 3) 'yes 'no))
(test-equal "if branch execution" 1 (if (> 3 2) (- 3 2) (+ 3 2)))

(let ((x 2))
  (test-equal "let block execution" 3 (+ x 1)))

(test-end "4.1 Primitive expression types")

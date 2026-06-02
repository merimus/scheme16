(test-begin "case-lambda")

(define any-arity
  (case-lambda 
    (() 'zero)
    ((x) x)
    ((x y) (cons x y))
    ((x y z) (list x y z))
    (args (cons 'many args))))

(test-equal 'zero (any-arity))
(test-equal 1 (any-arity 1))
(test-equal '(1 . 2) (any-arity 1 2))
(test-equal '(1 2 3) (any-arity 1 2 3))
(test-equal '(many 1 2 3 4) (any-arity 1 2 3 4))

(define rest-arity
  (case-lambda 
    (() '(zero))
    ((x) (list 'one x))
    ((x y) (list 'two x y))
    ((x y . z) (list 'more x y z))))

(test-equal '(zero) (rest-arity))
(test-equal '(one 1) (rest-arity 1))
(test-equal '(two 1 2) (rest-arity 1 2))
(test-equal '(more 1 2 (3)) (rest-arity 1 2 3))

(define dead-clause
  (case-lambda
    ((x . y) 'many)
    (() 'none)
    (foo 'unreachable)))

(test-equal 'none (dead-clause))
(test-equal 'many (dead-clause 1))
(test-equal 'many (dead-clause 1 2))
(test-equal 'many (dead-clause 1 2 3))

(test-end)

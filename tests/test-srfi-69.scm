(import (scheme base) (scheme write) (srfi 69) (srfi 64))

(test-begin "srfi-69-tests")

(test-assert "string-hash equal" (= (string-hash "hello") (string-hash "hello")))
(test-assert "string-ci-hash ci" (= (string-ci-hash "hello") (string-ci-hash "HELLO")))

(let ((ht (make-hash-table)))
  (test-assert "hash-table? positive" (hash-table? ht))
  (test-equal "hash-table-size initially 0" 0 (hash-table-size ht))
  
  (hash-table-set! ht 'a 10)
  (hash-table-set! ht 'b 20)
  
  (test-equal "hash-table-size is 2" 2 (hash-table-size ht))
  (test-equal "hash-table-ref key a" 10 (hash-table-ref ht 'a))
  (test-equal "hash-table-ref key b" 20 (hash-table-ref ht 'b))
  (test-equal "hash-table-ref/default c default" 99 (hash-table-ref/default ht 'c 99))
  
  (test-assert "hash-table-exists? a" (hash-table-exists? ht 'a))
  (test-assert "hash-table-exists? c no" (not (hash-table-exists? ht 'c)))
  
  (hash-table-update! ht 'a (lambda (x) (* x 2)))
  (test-equal "hash-table-update! key a" 20 (hash-table-ref ht 'a))
  
  (hash-table-delete! ht 'a)
  (test-assert "hash-table-exists? a deleted" (not (hash-table-exists? ht 'a)))
  (test-equal "hash-table-size is 1" 1 (hash-table-size ht)))

(let ((ht2 (alist->hash-table '((x . 1) (y . 2) (z . 3)))))
  (test-equal "alist->hash-table size" 3 (hash-table-size ht2))
  (test-equal "alist->hash-table val y" 2 (hash-table-ref ht2 'y))
  
  (let ((keys (hash-table-keys ht2))
        (vals (hash-table-values ht2)))
    (test-assert "hash-table-keys length" (= 3 (length keys)))
    (test-assert "hash-table-values length" (= 3 (length vals))))
  
  (let ((copied (hash-table-copy ht2)))
    (test-equal "hash-table-copy size" 3 (hash-table-size copied))
    (test-equal "hash-table-copy val y" 2 (hash-table-ref copied 'y))))

(test-assert "hash complex number" (integer? (hash -1.0-0.5i)))
(test-assert "hash-by-identity complex number" (integer? (hash-by-identity -1.0-0.5i)))
(test-assert "hash complex equal" (= (hash -1.0-0.5i) (hash -1.0-0.5i)))

(let ((ht (make-hash-table equal? hash)))
  (hash-table-set! ht -1.0-0.5i 42)
  (test-equal "hash-table complex key" 42 (hash-table-ref ht -1.0-0.5i)))

(let ((ht-eq (make-hash-table eq? hash-by-identity)))
  (let ((p (list -1.0-0.5i 0.005 'n)))
    (hash-table-set! ht-eq p "loc")
    (test-equal "hash-table pair with complex car key" "loc" (hash-table-ref ht-eq p))))

(test-end "srfi-69-tests")


;; Unit tests for Loop Invariant Code Motion (LICM)
(import (scheme base)
        (scheme write)
        (licm))

(define (assert-equal? name expected actual)
  (if (equal? expected actual)
      (begin
        (display "PASS: ")
        (display name)
        (newline))
      (begin
        (display "FAIL: ")
        (display name)
        (display " - expected: ")
        (write expected)
        (display ", got: ")
        (write actual)
        (newline)
        (error 'test-failure name))))

;; Test 1: Hoist loop-invariant vector-length outside loop
;; Input:
;; (Let ((v (Var some_vec)))
;;   (Letrec ((loop (JoinLabel loop_lbl (i acc)
;;                    (If (Less (Var i) (VectorLength (Var v)))
;;                        (Jump (Var loop_lbl) ((Plus (Var i) (Int 1)) (Plus (Var acc) (Var i))))
;;                        (Var acc)))))
;;     (Jump (Var loop_lbl) ((Int 0) (Int 0)))))
(let* ((ast '(Let ((v (Var some_vec)))
               (Letrec ((loop (JoinLabel loop_lbl (i acc)
                                (If (Less (Var i) (VectorLength (Var v)))
                                    (Jump (Var loop_lbl) ((Plus (Var i) (Int 1)) (Plus (Var acc) (Var i))))
                                    (Var acc)))))
                 (Jump (Var loop_lbl) ((Int 0) (Int 0))))))
       (result (licm-ast ast)))
  ;; VectorLength should now be hoisted into an outer Let before the JoinLabel/Letrec
  (assert-equal? "licm-hoist-vector-length" #t (loop-has-hoisted-invariant? result)))

;; Test 2: Hoist invariant arithmetic computation
;; (JoinLabel loop_lbl (i)
;;   (If (Less (Var i) (Int 100))
;;       (Jump (Var loop_lbl) ((Plus (Var i) (Plus (Var k) (Int 5)))))
;;       (Var i)))
(let* ((ast '(Let ((k (Int 10)))
               (Letrec ((loop (JoinLabel loop_lbl (i)
                                (If (Less (Var i) (Int 100))
                                    (Jump (Var loop_lbl) ((Plus (Var i) (Plus (Var k) (Int 5)))))
                                    (Var i)))))
                 (Jump (Var loop_lbl) ((Int 0))))))
       (result (licm-ast ast)))
  (assert-equal? "licm-hoist-arithmetic" #t (loop-has-hoisted-invariant? result)))

;; Test 3: Do NOT hoist variant expression depending on loop parameter
;; (JoinLabel loop_lbl (i)
;;   (If (Less (Var i) (Int 100))
;;       (Jump (Var loop_lbl) ((Plus (Var i) (Int 1))))
;;       (Var i)))
(let* ((ast '(Letrec ((loop (JoinLabel loop_lbl (i)
                              (If (Less (Var i) (Int 100))
                                  (Jump (Var loop_lbl) ((Plus (Var i) (Int 1))))
                                  (Var i)))))
               (Jump (Var loop_lbl) ((Int 0)))))
       (result (licm-ast ast)))
  ;; (Plus (Var i) (Int 1)) depends on i, so no hoisting should happen
  (assert-equal? "licm-variant-not-hoisted" #f (loop-has-hoisted-invariant? result)))

(display "All LICM unit tests passed!\n")

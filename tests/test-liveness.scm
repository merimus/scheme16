(import (scheme base)
        (scheme write)
        (scheme cxr)
        (srfi 1)
        (codegen reg-alloc))

(define (test-equal? name expected actual)
  (if (equal? expected actual)
      (display (string-append "PASS: " name "\n"))
      (begin
        (display (string-append "FAIL: " name "\n"))
        (display "  Expected: ") (write expected) (newline)
        (display "  Actual:   ") (write actual) (newline)
        (error 'test_failed name))))

;; 1. Test collect-vars-from-insn
(test-equal? "collect-vars from simple movq"
             '(x)
             (collect-vars-from-insn '(movq (var x int) %rax)))

(test-equal? "collect-vars from offset movq"
             '(y)
             (collect-vars-from-insn '(movq (offset (var y int) %rbp) %rsi)))

(test-equal? "collect-vars from no vars instruction"
             '()
             (collect-vars-from-insn '(movq %r10 %r11)))

(test-equal? "collect-vars from instruction with multiple vars"
             '(y x)
             (collect-vars-from-insn '(addq (var x int) (var y int))))

;; 2. Test analyze-liveness
(let* ((insns '(
                (movq (imm 1) (var x int))      ; 0: def x
                (movq (imm 2) (var y int))      ; 1: def y
                (addq (var x int) (var y int))  ; 2: use x (last use), def/use y
                (movq (var y int) %rax)         ; 3: use y (last use)
               ))
       (result (analyze-liveness insns)))
  (test-equal? "Liveness interval for x" '(x 0 2) (assoc 'x result))
  (test-equal? "Liveness interval for y" '(y 1 3) (assoc 'y result))
  (test-equal? "Interval list sorted by start index"
               '((x 0 2) (y 1 3))
               result))

;; 3. Test sequential and overlapping lifetimes
(let* ((insns '(
                (movq (imm 5) (var a int))      ; 0: def a
                (movq (var a int) %rdi)         ; 1: last use a
                (movq (imm 10) (var b int))     ; 2: def b
                (movq (var b int) %rsi)         ; 3: last use b
               ))
       (result (analyze-liveness insns)))
  (test-equal? "Interval a" '(a 0 1) (assoc 'a result))
  (test-equal? "Interval b" '(b 2 3) (assoc 'b result))
  (test-equal? "Interval list sequential"
               '((a 0 1) (b 2 3))
               result))

;; 4. Test linear-scan-allocate (with 3 physical registers)
;; Case A: 3 variables, no spills
(let* ((intervals '((a 0 5) (b 1 3) (c 2 4)))
       (alloc (linear-scan-allocate intervals))
       (regs (car alloc))
       (spills (cadr alloc)))
  (test-equal? "No spills when <= 3 overlapping variables" '() spills)
  (test-equal? "All 3 variables get registers" 3 (length regs))
  ;; Check that they all get distinct physical registers
  (let ((allocated-regs (map cdr regs)))
    (test-equal? "Registers are unique"
                 #t
                 (and (not (eq? (list-ref allocated-regs 0) (list-ref allocated-regs 1)))
                      (not (eq? (list-ref allocated-regs 0) (list-ref allocated-regs 2)))
                      (not (eq? (list-ref allocated-regs 1) (list-ref allocated-regs 2)))))))

;; Case B: 4 overlapping variables, 1 spill (longest interval spilled)
(let* ((intervals '(
                    (a 0 5)
                    (b 1 8) ; longest interval, should be spilled when d is processed!
                    (c 2 6)
                    (d 3 4)
                   ))
       (alloc (linear-scan-allocate intervals))
       (regs (car alloc))
       (spills (cadr alloc)))
  (test-equal? "Exactly 1 spill" 1 (length spills))
  (test-equal? "Spilled variable is b" 'b (caar spills))
  (test-equal? "3 variables are allocated" 3 (length regs))
  (test-equal? "Variable b is not allocated" #f (assoc 'b regs))
  (test-equal? "Variable a is allocated" #t (not (not (assoc 'a regs))))
  (test-equal? "Variable c is allocated" #t (not (not (assoc 'c regs))))
  (test-equal? "Variable d is allocated" #t (not (not (assoc 'd regs)))))

;; 5. Test allocate-spill-slots (with slot reuse)
;; Case A: No overlap, slots should be reused
(let* ((spills '((a 0 1) (b 2 3)))
       (slots (allocate-spill-slots spills)))
  (test-equal? "Variable a gets slot 1" 1 (cdr (assoc 'a slots)))
  (test-equal? "Variable b reuses slot 1" 1 (cdr (assoc 'b slots))))

;; Case B: Overlapping spills, distinct slots
(let* ((spills '((a 0 2) (b 1 3)))
       (slots (allocate-spill-slots spills)))
  (test-equal? "Variable a gets slot 1" 1 (cdr (assoc 'a slots)))
  (test-equal? "Variable b gets slot 2" 2 (cdr (assoc 'b slots))))

;; Case C: Complex overlap and reuse
(let* ((spills '(
                 (a 0 1)  ; slot 1, active until 1
                 (b 0 3)  ; slot 2, active until 3
                 (c 2 4)  ; starts at 2. a is expired (ended 1), so slot 1 is free! c gets slot 1!
                 (d 5 6)  ; starts at 5. b and c are both expired (ended 3 and 4). d gets slot 1!
                ))
       (slots (allocate-spill-slots spills)))
  (test-equal? "a gets slot 1" 1 (cdr (assoc 'a slots)))
  (test-equal? "b gets slot 2" 2 (cdr (assoc 'b slots)))
  (test-equal? "c gets slot 1 (reused from a)" 1 (cdr (assoc 'c slots)))
  (test-equal? "d gets slot 1 (reused from c)" 1 (cdr (assoc 'd slots))))

(display "All register allocator unit tests passed successfully!\n")

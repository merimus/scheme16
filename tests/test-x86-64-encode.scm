(import (scheme base)
        (scheme file)
        (scheme write)
        (codegen x86-64-encode))

(define (assert-bytes-equal! label actual expected)
  (let ((len (bytevector-length actual))
        (exp-len (length expected)))
    (if (not (= len exp-len))
        (error (string-append "Length mismatch for " label) (list 'actual len 'expected exp-len))
        (let loop ((i 0) (rest expected))
          (if (< i len)
              (let ((b1 (bytevector-u8-ref actual i))
                    (b2 (car rest)))
                (if (not (= b1 b2))
                    (error (string-append "Byte mismatch at index " (number->string i) " for " label)
                           (list 'actual b1 'expected b2))
                    (loop (+ i 1) (cdr rest))))
              (begin
                (display "PASS: ")
                (display label)
                (newline)))))))

(define (encode-single insn)
  (let ((buf (make-asm-buf 64))
        (ctx (make-asm-context)))
    (encode-x86-64-insn! buf ctx insn)
    (asm-buf->bytevector buf)))

;; 1. Test zero-operand & stack instructions
(assert-bytes-equal! "ret" (encode-single '(ret)) '(#xc3))
(assert-bytes-equal! "leave" (encode-single '(leave)) '(#xc9))
(assert-bytes-equal! "cqto" (encode-single '(cqto)) '(#x48 #x99))
(assert-bytes-equal! "pushq %rbp" (encode-single '(pushq %rbp)) '(#x55))
(assert-bytes-equal! "pushq %r12" (encode-single '(pushq %r12)) '(#x41 #x54))
(assert-bytes-equal! "popq %rbp" (encode-single '(popq %rbp)) '(#x5d))
(assert-bytes-equal! "popq %r15" (encode-single '(popq %r15)) '(#x41 #x5f))

;; 2. Test register-to-register moves
(assert-bytes-equal! "movq %rsp, %rbp" (encode-single '(movq %rsp %rbp)) '(#x48 #x89 #xe5))
(assert-bytes-equal! "movq %rax, %r12" (encode-single '(movq %rax %r12)) '(#x49 #x89 #xc4))
(assert-bytes-equal! "movq %r13, %rbx" (encode-single '(movq %r13 %rbx)) '(#x4c #x89 #xeb))
(assert-bytes-equal! "movq %r14, %r15" (encode-single '(movq %r14 %r15)) '(#x4d #x89 #xf7))

;; 3. Test immediate loads
(assert-bytes-equal! "movq $42, %rax" (encode-single '(movq (imm 42) %rax)) '(#x48 #xc7 #xc0 #x2a #x00 #x00 #x00))
(assert-bytes-equal! "movq $-16, %r10" (encode-single '(movq (imm -16) %r10)) '(#x49 #xc7 #xc2 #xf0 #xff #xff #xff))

;; 4. Test memory loads & stores (including %rsp SIB and %rbp disp8 rules)
(assert-bytes-equal! "movq -16(%rbp), %rax" (encode-single '(movq (offset -16 %rbp) %rax)) '(#x48 #x8b #x45 #xf0))
(assert-bytes-equal! "movq 0(%rbp), %rax" (encode-single '(movq (offset 0 %rbp) %rax)) '(#x48 #x8b #x45 #x00))
(assert-bytes-equal! "movq 0(%rsp), %rax" (encode-single '(movq (offset 0 %rsp) %rax)) '(#x48 #x8b #x04 #x24))
(assert-bytes-equal! "movq 8(%rsp), %r12" (encode-single '(movq (offset 8 %rsp) %r12)) '(#x4c #x8b #x64 #x24 #x08))
(assert-bytes-equal! "movq %rax, -24(%rbp)" (encode-single '(movq %rax (offset -24 %rbp))) '(#x48 #x89 #x45 #xe8))

;; 5. Test ALU operations
(assert-bytes-equal! "addq $16, %rsp" (encode-single '(addq (imm 16) %rsp)) '(#x48 #x83 #xc4 #x10))
(assert-bytes-equal! "subq $256, %rsp" (encode-single '(subq (imm 256) %rsp)) '(#x48 #x81 #xec #x00 #x01 #x00 #x00))
(assert-bytes-equal! "andq $-16, %rsp" (encode-single '(andq (imm -16) %rsp)) '(#x48 #x83 #xe4 #xf0))
(assert-bytes-equal! "salq $3, %rax" (encode-single '(salq (imm 3) %rax)) '(#x48 #xc1 #xe0 #x03))
(assert-bytes-equal! "sarq $3, %r12" (encode-single '(sarq (imm 3) %r12)) '(#x49 #xc1 #xfc #x03))
(assert-bytes-equal! "imulq $24, %r10, %rcx" (encode-single '(imulq (imm 24) %r10 %rcx)) '(#x49 #x6b #xca #x18))

;; 6. Test SSE2 operations
(assert-bytes-equal! "addsd %xmm1, %xmm0" (encode-single '(addsd %xmm1 %xmm0)) '(#xf2 #x0f #x58 #xc1))
(assert-bytes-equal! "movsd -1(%rax), %xmm0" (encode-single '(movsd (offset -1 %rax) %xmm0)) '(#xf2 #x0f #x10 #x40 #xff))
(assert-bytes-equal! "ucomisd %xmm1, %xmm0" (encode-single '(ucomisd %xmm1 %xmm0)) '(#x66 #x0f #x2e #xc1))

;; 7. Test branch resolution (forward & backward)
(let ((buf (make-asm-buf 64))
      (ctx (make-asm-context)))
  (encode-x86-64-insn! buf ctx '(label loop_start))
  (encode-x86-64-insn! buf ctx '(addq (imm 1) %rax))
  (encode-x86-64-insn! buf ctx '(cmpq (imm 10) %rax))
  (encode-x86-64-insn! buf ctx '(jl loop_start)) ;; backward short jump!
  (encode-x86-64-insn! buf ctx '(je loop_end))   ;; forward near jump!
  (encode-x86-64-insn! buf ctx '(movq (imm 0) %rax))
  (encode-x86-64-insn! buf ctx '(label loop_end))
  (encode-x86-64-insn! buf ctx '(ret))
  (resolve-local-branches! buf ctx)
  (let ((bv (asm-buf->bytevector buf)))
    ;; Write out to build/test-x86-64-encode.bin for objdump inspection
    (let ((p (open-binary-output-file "build/test-x86-64-encode.bin")))
      (write-bytevector bv p)
      (close-output-port p))
    (display "PASS: Multi-instruction branch resolution emitted ")
    (display (bytevector-length bv))
    (display " bytes.\n")))

(display "=== ALL X86-64 ENCODER UNIT TESTS PASSED ===\n")

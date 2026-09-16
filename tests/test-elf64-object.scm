(import (scheme base)
        (scheme file)
        (scheme write)
        (codegen x86-64-encode)
        (codegen elf64))

;; Assemble a function:
;; long native_add_42(long x) {
;;   return x + 42;
;; }
;; System V AMD64 ABI: argument x is in %rdi, return value in %rax.
(let ((buf (make-asm-buf 64))
      (ctx (make-asm-context)))
  (encode-x86-64-insn! buf ctx '(label native_add_42))
  (encode-x86-64-insn! buf ctx '(pushq %rbp))
  (encode-x86-64-insn! buf ctx '(movq %rsp %rbp))
  (encode-x86-64-insn! buf ctx '(movq %rdi %rax))
  (encode-x86-64-insn! buf ctx '(addq (imm 42) %rax))
  (encode-x86-64-insn! buf ctx '(popq %rbp))
  (encode-x86-64-insn! buf ctx '(ret))
  (resolve-local-branches! buf ctx)

  (let ((text-bv (asm-buf->bytevector buf))
        (rodata-bv (make-bytevector 0 0))
        (data-bv (make-bytevector 0 0))
        ;; Export native_add_42 as a global function symbol in section 1 (.text), offset 0, STT_FUNC (2)
        (defined-symbols '(("native_add_42" 1 0 #t 2))))
    (write-elf64-object-file "build/test-native-elf.o"
                             text-bv rodata-bv data-bv
                             defined-symbols
                             '() '() '())
    (display "Successfully emitted ELF64 object file: build/test-native-elf.o\n")))

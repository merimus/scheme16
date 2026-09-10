(define-library (codegen lir)
  (export lir->assembly)
  (import (scheme base)
          (scheme match)
          (scheme write)
          (scheme cxr)
          (scheme16 compat)
          (codegen stackmap)
          (codegen context))
  (begin
    (define (lir-flat-map proc lst)
      (letrec ((append-reverse (lambda (l acc)
                                 (if (null? l)
                                     acc
                                     (append-reverse (cdr l) (cons (car l) acc))))))
        (let loop ((l lst) (acc '()))
          (if (null? l)
              (reverse acc)
              (loop (cdr l) (append-reverse (proc (car l)) acc))))))

    (define (lir->assembly-insn insn ctx)
      (match insn
        (('box-fixnum src dest)
         (if (eq? src dest)
             (list (list 'salq '(imm 3) dest))
             (list (list 'movq src dest)
                   (list 'salq '(imm 3) dest))))

        (('unbox-fixnum src dest)
         (if (eq? src dest)
             (list (list 'sarq '(imm 3) dest))
             (list (list 'movq src dest)
                   (list 'sarq '(imm 3) dest))))

        (('box-flonum src dest label local-count frame-size arg-count asid)
         (let ((moves '()))
           (let ((moves (if (eq? src '%xmm0) moves (cons (list 'movsd src '%xmm0) moves))))
             (let ((moves (cons (list 'movq (list 'imm asid) '%rdi) moves)))
               (let ((call (list 'c-call-with-label "allocate_flonum" label local-count frame-size arg-count)))
                 (let ((post (if (eq? dest '%rax) '() (list (list 'movq '%rax dest)))))
                   (append (reverse moves) (list call) post)))))))

        (('unbox-flonum src dest)
         (if (symbol? src)
             (list (list 'movsd (list 'offset -1 src) dest))
             (list (list 'movq src '%r10)
                   (list 'movsd '(offset -1 %r10) dest))))

        ;; 1. LIR Macro: Safepoint
        (('safepoint label local-count frame-size arg-count)
         (register-stackmap! (codegen-context-stackmaps ctx) label local-count frame-size arg-count)
         (list (list 'comment (string-append "safepoint registered: " (symbol->string label)
                                             " local-count=" (number->string local-count)
                                             " frame-size=" (number->string frame-size)
                                             " arg-count=" (number->string arg-count)))))

        (('cooperative-gc-check label-no-gc local-count frame-size)
         (let ((label-ret (gensym)))
           (register-stackmap! (codegen-context-stackmaps ctx) label-ret local-count frame-size 0)
           (list
             '(raw "    movq gc_pending@gottpoff(%rip), %r11\n")
             '(raw "    cmpl $0, %fs:(%r11)\n")
             (list 'je label-no-gc)
             
             ;; Save callee-saved registers to thread descriptor!
             '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
             '(raw "    movq %fs:(%r11), %r11\n")
             '(raw "    movq %rbx, 128(%r11)\n")
             '(raw "    movq %r12, 136(%r11)\n")
             '(raw "    movq %r13, 144(%r11)\n")
             '(raw "    movq %r15, 176(%r11)\n")
             
             '(movq %rsp %r11)
             '(subq (imm 8) %rsp)
             '(andq (imm -16) %rsp)
             '(movq %r11 (offset 0 %rsp))
             '(call "check_gc_pending")
             (list 'label label-ret)
             '(movq (offset 0 %rsp) %rsp)
             
             ;; Restore callee-saved registers from thread descriptor!
             '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
             '(raw "    movq %fs:(%r11), %r11\n")
             '(raw "    movq 128(%r11), %rbx\n")
             '(raw "    movq 136(%r11), %r12\n")
             '(raw "    movq 144(%r11), %r13\n")
             '(raw "    movq 176(%r11), %r15\n")
             '(raw "    movq 184(%r11), %r14\n")
             
             (list 'label label-no-gc))))

        ;; 3. LIR Macro: C Call (Standard)
        (('c-call func-name)
         (list 
           '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
           '(raw "    movq %fs:(%r11), %r11\n")
           '(raw "    movq %r15, 176(%r11)\n")
           '(raw "    movq in_c_runtime@gottpoff(%rip), %r11\n")
           '(raw "    movl $1, %fs:(%r11)\n")
           '(movq %rsp %r11)
           '(subq (imm 8) %rsp)
           '(andq (imm -16) %rsp)
           '(movq %r11 (offset 0 %rsp))
           (list 'call func-name)
           '(movq (offset 0 %rsp) %rsp)
           '(raw "    movq in_c_runtime@gottpoff(%rip), %r11\n")
           '(raw "    movl $0, %fs:(%r11)\n")
           '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
           '(raw "    movq %fs:(%r11), %r11\n")
           '(raw "    movq 176(%r11), %r15\n")
           '(raw "    movq 184(%r11), %r14\n")))

        ;; 4. LIR Macro: C Call With Label (compiled as blocking for absolute GC safety!)
        (('c-call-with-label func-name label local-count frame-size arg-count)
         (register-stackmap! (codegen-context-stackmaps ctx) label local-count frame-size arg-count)
         (list 
           '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
           '(raw "    movq %fs:(%r11), %r11\n")
           '(raw "    movq %rbp, 96(%r11)\n")
           (list 'leaq (list 'offset label '%rip) '%rax)
           '(raw "    movq %rax, 152(%r11)\n")
           
           ;; Save callee-saved registers to thread descriptor!
           '(raw "    movq %rbx, 128(%r11)\n")
           '(raw "    movq %r12, 136(%r11)\n")
           '(raw "    movq %r13, 144(%r11)\n")
           '(raw "    movq %r15, 176(%r11)\n")
           
           '(pushq %rdi)
           '(pushq %rsi)
           '(pushq %rdx)
           '(pushq %rcx)
           '(pushq %r8)
           '(pushq %r9)
           
           '(movq %rsp %r11)
           '(subq (imm 8) %rsp)
           '(andq (imm -16) %rsp)
           '(movq %r11 (offset 0 %rsp))
           (list 'call func-name)
           (list 'label label)
           '(movq (offset 0 %rsp) %rsp)
           
           '(popq %r9)
           '(popq %r8)
           '(popq %rcx)
           '(popq %rdx)
           '(popq %rsi)
           '(popq %rdi)
           
           '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
           '(raw "    movq %fs:(%r11), %r11\n")
           '(raw "    movq $0, 96(%r11)\n")
           '(raw "    movq $0, 152(%r11)\n")
           
           ;; Restore callee-saved registers from thread descriptor!
           '(raw "    movq 128(%r11), %rbx\n")
           '(raw "    movq 136(%r11), %r12\n")
           '(raw "    movq 144(%r11), %r13\n")
           '(raw "    movq 176(%r11), %r15\n")
           '(raw "    movq 184(%r11), %r14\n")))

        ;; 5. LIR Macro: C Call Blocking
        (('c-call-blocking func-name label local-count frame-size arg-count)
         (register-stackmap! (codegen-context-stackmaps ctx) label local-count frame-size arg-count)
         (list 
           '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
           '(raw "    movq %fs:(%r11), %r11\n")
           '(raw "    movq %rbp, 96(%r11)\n")
           (list 'leaq (list 'offset label '%rip) '%rax)
           '(raw "    movq %rax, 152(%r11)\n")
           
           ;; Save callee-saved registers to thread descriptor!
           '(raw "    movq %rbx, 128(%r11)\n")
           '(raw "    movq %r12, 136(%r11)\n")
           '(raw "    movq %r13, 144(%r11)\n")
           '(raw "    movq %r15, 176(%r11)\n")
           
           '(pushq %rdi)
           '(pushq %rsi)
           '(pushq %rdx)
           '(pushq %rcx)
           '(pushq %r8)
           '(pushq %r9)
           
           '(movq %rsp %r11)
           '(subq (imm 8) %rsp)
           '(andq (imm -16) %rsp)
           '(movq %r11 (offset 0 %rsp))
           '(call "scheme_enter_blocking_call")
           '(movq (offset 0 %rsp) %rsp)
           
           '(popq %r9)
           '(popq %r8)
           '(popq %rcx)
           '(popq %rdx)
           '(popq %rsi)
           '(popq %rdi)
           
           '(movq %rsp %r11)
           '(subq (imm 8) %rsp)
           '(andq (imm -16) %rsp)
           '(movq %r11 (offset 0 %rsp))
           (list 'call func-name)
           (list 'label label)
           '(movq (offset 0 %rsp) %rsp)
           
           '(pushq %rax)
           '(movq %rsp %r11)
           '(subq (imm 8) %rsp)
           '(andq (imm -16) %rsp)
           '(movq %r11 (offset 0 %rsp))
           '(call "scheme_exit_blocking_call")
           '(movq (offset 0 %rsp) %rsp)
           '(popq %rax)
           
           '(raw "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
           '(raw "    movq %fs:(%r11), %r11\n")
           '(raw "    movq $0, 96(%r11)\n")
           '(raw "    movq $0, 152(%r11)\n")
           
           ;; Restore callee-saved registers from thread descriptor!
           '(raw "    movq 128(%r11), %rbx\n")
           '(raw "    movq 136(%r11), %r12\n")
           '(raw "    movq 144(%r11), %r13\n")
           '(raw "    movq 176(%r11), %r15\n")
           '(raw "    movq 184(%r11), %r14\n")))

        ;; 6. LIR Macro: GC Write Barrier
        (('write-barrier val-reg slot-reg)
         (let ((label-no-barrier (gensym))
               (label-pop-done (gensym))
               (label-overflow (gensym)))
           (list
             ;; Preserve registers
             '(pushq %r10)
             '(pushq %r8)
             '(pushq %r9)

             ;; 1. Check if written value is a heap pointer
             (list 'movq val-reg '%r10)
             '(andq (imm 7) %r10)
             '(cmpq (imm 1) %r10)
             (list 'jne label-pop-done)

             ;; 2. Check if slot address is in Old Gen active space
             '(raw "    movq old_gen_active_start@GOTPCREL(%rip), %r10\n")
             (list 'cmpq '(offset 0 %r10) slot-reg)
             (list 'jb label-pop-done)
             '(raw "    movq old_gen_active_end@GOTPCREL(%rip), %r10\n")
             (list 'cmpq '(offset 0 %r10) slot-reg)
             (list 'jae label-pop-done)
             
             ;; 3. Record slot address in remembered_set
             '(raw "    movq remembered_set_count@gottpoff(%rip), %r10\n")
             '(raw "    movq %fs:(%r10), %r8\n")
             '(raw "    movq remembered_set_capacity@gottpoff(%rip), %r9\n")
             '(raw "    movq %fs:(%r9), %r9\n")
             '(cmpq %r9 %r8)
             (list 'jae label-overflow)
             '(raw "    movq remembered_set@gottpoff(%rip), %r9\n")
             '(raw "    movq %fs:(%r9), %r9\n")
             (list 'movq slot-reg (list 'offset 0 '%r9 '%r8 8))
             '(raw "    incq %fs:(%r10)\n")
             
             ;; Normal exit from barrier code: pop and done
             (list 'label label-pop-done)
             '(popq %r9)
             '(popq %r8)
             '(popq %r10)
             (list 'jmp label-no-barrier)
             
             ;; Overflow handler
             (list 'label label-overflow)
             (list 'movq slot-reg '%rdi)
             '(movq %rsp %r11)
             '(subq (imm 8) %rsp)
             '(andq (imm -16) %rsp)
             '(movq %r11 (offset 0 %rsp))
             '(call "scheme_remembered_set_overflow")
             '(movq (offset 0 %rsp) %rsp)
             '(popq %r9)
             '(popq %r8)
             '(popq %r10)
             
             (list 'label label-no-barrier))))

        ;; Default: 1-to-1 mapping for low level instructions
        (else (list insn))))

    (define (lir->assembly instructions ctx)
      (lir-flat-map (lambda (insn)
                      (lir->assembly-insn insn ctx))
                    instructions))
  ))

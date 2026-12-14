;;; Native x86-64 Binary Instruction Encoder for Scheme16
;;; Encodes Scheme16 LIR S-expression instructions directly into x86-64 machine code bytevectors.

(define-library (codegen x86-64-encode)
  (export make-asm-buf
          asm-buf-pos
          asm-buf-bv
          asm-buf-emit-u8!
          asm-buf-emit-u16!
          asm-buf-emit-u32!
          asm-buf-emit-u64!
          asm-buf-emit-uleb128!
          asm-buf-emit-sleb128!
          asm-buf-emit-asciz!
          asm-buf-align!
          asm-buf-patch-s32!
          asm-buf-patch-u64!
          asm-buf->bytevector
          reg-id
          reg-is-ext?
          reg-is-xmm?
          encode-x86-64-insn!
          make-asm-context
          asm-context-labels
          asm-context-lookup-label
          asm-context-define-label!
          asm-context-relocs
          asm-context-add-reloc!
          asm-context-patches
          asm-context-locs
          resolve-local-branches!)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (srfi 69)
          (scheme16 compat)
          (scheme16 constants))
  (begin
    (define (void) #f)
    (define (logand a b) (%and a b))
    (define (logior . args)
      (let loop ((l args) (acc 0))
        (if (null? l) acc (loop (cdr l) (%or acc (car l))))))
    (define (ash val count) (%ashift val count))
    (define (bit-and a b) (%and a b))
    (define (bit-or . args)
      (let loop ((l args) (acc 0))
        (if (null? l) acc (loop (cdr l) (%or acc (car l))))))
    (define (bit-ash val count) (%ashift val count))

    ;; ========================================================================
    ;; 1. Expandable Binary Buffer (asm-buf)
    ;; ========================================================================
    (define-record-type asm-buf-rec
      (%make-asm-buf bv pos)
      asm-buf?
      (bv asm-buf-bv set-asm-buf-bv!)
      (pos asm-buf-pos set-asm-buf-pos!))

    (define (make-asm-buf . opt-cap)
      (let ((cap (if (null? opt-cap) 4096 (car opt-cap))))
        (%make-asm-buf (make-bytevector cap 0) 0)))

    (define (asm-buf-ensure! buf needed)
      (let* ((bv (asm-buf-bv buf))
             (pos (asm-buf-pos buf))
             (cap (bytevector-length bv)))
        (if (> (+ pos needed) cap)
            (let* ((new-cap (max (* cap 2) (+ pos needed 256)))
                   (new-bv (make-bytevector new-cap 0)))
              (bytevector-copy! new-bv 0 bv 0 pos)
              (set-asm-buf-bv! buf new-bv))
            #f)))

    (define (asm-buf-emit-u8! buf byte)
      (asm-buf-ensure! buf 1)
      (let ((pos (asm-buf-pos buf)))
        (bytevector-u8-set! (asm-buf-bv buf) pos (bit-and byte 255))
        (set-asm-buf-pos! buf (+ pos 1))))

    (define (asm-buf-emit-u16! buf val)
      (asm-buf-ensure! buf 2)
      (asm-buf-emit-u8! buf (bit-and val 255))
      (asm-buf-emit-u8! buf (bit-and (bit-ash val -8) 255)))

    (define (asm-buf-emit-u32! buf val)
      (asm-buf-ensure! buf 4)
      (asm-buf-emit-u8! buf (bit-and val 255))
      (asm-buf-emit-u8! buf (bit-and (bit-ash val -8) 255))
      (asm-buf-emit-u8! buf (bit-and (bit-ash val -16) 255))
      (asm-buf-emit-u8! buf (bit-and (bit-ash val -24) 255)))

    (define (asm-buf-emit-u64! buf val)
      (asm-buf-ensure! buf 8)
      (let* ((lo32 (modulo val 4294967296))
             (q    (quotient (- val lo32) 4294967296))
             (hi32 (modulo q 4294967296)))
        (asm-buf-emit-u32! buf lo32)
        (asm-buf-emit-u32! buf hi32)))

    (define (asm-buf-emit-uleb128! buf val)
      (let loop ((v val))
        (let ((byte (bit-and v #x7f))
              (next (bit-ash v -7)))
          (if (= next 0)
              (asm-buf-emit-u8! buf byte)
              (begin
                (asm-buf-emit-u8! buf (bit-or byte #x80))
                (loop next))))))

    (define (asm-buf-emit-sleb128! buf val)
      (let loop ((v val))
        (let ((byte (bit-and v #x7f))
              (next (bit-ash v -7)))
          (if (or (and (= next 0) (= (bit-and byte #x40) 0))
                  (and (= next -1) (not (= (bit-and byte #x40) 0))))
              (asm-buf-emit-u8! buf byte)
              (begin
                (asm-buf-emit-u8! buf (bit-or byte #x80))
                (loop next))))))

    (define (asm-buf-emit-asciz! buf str)
      (let ((len (string-length str)))
        (let loop ((i 0))
          (if (< i len)
              (begin
                (asm-buf-emit-u8! buf (string-ref-int str i))
                (loop (+ i 1)))
              (asm-buf-emit-u8! buf 0)))))

    (define (asm-buf-align! buf align)
      (let* ((pos (asm-buf-pos buf))
             (rem (modulo pos align)))
        (if (> rem 0)
            (let loop ((n (- align rem)))
              (if (> n 0)
                  (begin
                    (asm-buf-emit-u8! buf 0)
                    (loop (- n 1)))
                  #f))
            #f)))

    (define (asm-buf-patch-s32! buf offset val)
      (let ((bv (asm-buf-bv buf)))
        (bytevector-u8-set! bv offset (bit-and val 255))
        (bytevector-u8-set! bv (+ offset 1) (bit-and (bit-ash val -8) 255))
        (bytevector-u8-set! bv (+ offset 2) (bit-and (bit-ash val -16) 255))
        (bytevector-u8-set! bv (+ offset 3) (bit-and (bit-ash val -24) 255))))

    (define (asm-buf-patch-u64! buf offset val)
      (let* ((lo32 (modulo val 4294967296))
             (q    (quotient (- val lo32) 4294967296))
             (hi32 (modulo q 4294967296)))
        (asm-buf-patch-s32! buf offset lo32)
        (asm-buf-patch-s32! buf (+ offset 4) hi32)))

    (define (asm-buf->bytevector buf)
      (let* ((pos (asm-buf-pos buf))
             (res (make-bytevector pos 0)))
        (bytevector-copy! res 0 (asm-buf-bv buf) 0 pos)
        res))

    ;; ========================================================================
    ;; 2. Assembler Context (Labels, Relocations, Local Patches, Source Locs)
    ;; ========================================================================
    (define-record-type asm-context-rec
      (%make-asm-context labels label-ht relocs patches locs)
      asm-context?
      (labels asm-context-labels set-asm-context-labels!)
      (label-ht asm-context-label-ht set-asm-context-label-ht!)
      (relocs asm-context-relocs set-asm-context-relocs!)
      (patches asm-context-patches set-asm-context-patches!)
      (locs asm-context-locs set-asm-context-locs!))

    (define (make-asm-context)
      (%make-asm-context '() (make-hash-table eq?) '() '() '()))

    (define (asm-context-define-label! ctx sym offset)
      (hash-table-set! (asm-context-label-ht ctx) sym offset)
      (set-asm-context-labels! ctx (cons (cons sym offset) (asm-context-labels ctx))))

    (define (asm-context-lookup-label ctx sym)
      (hash-table-ref/default (asm-context-label-ht ctx) sym #f))

    (define (split-symbol-addend sym-str)
      (let ((len (string-length sym-str)))
        (let loop ((i (- len 1)))
          (cond
            ((<= i 0) (cons sym-str 0))
            ((char=? (string-ref sym-str i) #\+)
             (let ((num (string->number (substring sym-str (+ i 1) len))))
               (if num
                   (cons (substring sym-str 0 i) num)
                   (cons sym-str 0))))
            (else (loop (- i 1)))))))

    (define (asm-context-add-reloc! ctx offset sym type addend)
      (let* ((sym-str (if (symbol? sym) (symbol->string sym) sym))
             (parsed (split-symbol-addend sym-str))
             (base-sym (car parsed))
             (extra-addend (cdr parsed)))
        (set-asm-context-relocs! ctx
          (cons (list offset base-sym type (+ addend extra-addend))
                (asm-context-relocs ctx)))))

    (define (asm-context-add-patch! ctx patch-offset insn-end-offset label-sym size)
      (set-asm-context-patches! ctx (cons (list patch-offset insn-end-offset label-sym size) (asm-context-patches ctx))))

    (define (asm-context-add-loc! ctx offset file-id line col)
      (set-asm-context-locs! ctx (cons (list offset file-id line col) (asm-context-locs ctx))))

    ;; Resolves local branch patches after assembly completes
    (define (resolve-local-branches! buf ctx)
      (for-each
        (lambda (patch)
          (let* ((patch-off (car patch))
                 (insn-end (cadr patch))
                 (lbl (caddr patch))
                 (sz (cadddr patch))
                 (target-off (asm-context-lookup-label ctx lbl)))
            (if target-off
                (let ((disp (- target-off insn-end)))
                  (if (= sz 4)
                      (asm-buf-patch-s32! buf patch-off disp)
                      (bytevector-u8-set! (asm-buf-bv buf) patch-off (logand disp 255))))
                ;; External symbol or cross-section reference -> emit relocation
                (asm-context-add-reloc! ctx patch-off (if (symbol? lbl) (symbol->string lbl) lbl) 'R_X86_64_PLT32 -4))))
        (asm-context-patches ctx)))

    ;; ========================================================================
    ;; 3. x86-64 Register Table & Prefix Helpers
    ;; ========================================================================
    (define (reg-id reg)
      (cond
        ((or (eq? reg '%rax) (eq? reg '%eax) (eq? reg '%ax) (eq? reg '%al) (eq? reg '%xmm0)) 0)
        ((or (eq? reg '%rcx) (eq? reg '%ecx) (eq? reg '%cx) (eq? reg '%cl) (eq? reg '%xmm1)) 1)
        ((or (eq? reg '%rdx) (eq? reg '%edx) (eq? reg '%dx) (eq? reg '%dl) (eq? reg '%xmm2)) 2)
        ((or (eq? reg '%rbx) (eq? reg '%ebx) (eq? reg '%bx) (eq? reg '%bl) (eq? reg '%xmm3)) 3)
        ((or (eq? reg '%rsp) (eq? reg '%esp) (eq? reg '%sp) (eq? reg '%spl) (eq? reg '%xmm4)) 4)
        ((or (eq? reg '%rbp) (eq? reg '%ebp) (eq? reg '%bp) (eq? reg '%bpl) (eq? reg '%xmm5)) 5)
        ((or (eq? reg '%rsi) (eq? reg '%esi) (eq? reg '%si) (eq? reg '%sil) (eq? reg '%xmm6)) 6)
        ((or (eq? reg '%rdi) (eq? reg '%edi) (eq? reg '%di) (eq? reg '%dil) (eq? reg '%xmm7)) 7)
        ((or (eq? reg '%r8)  (eq? reg '%r8d) (eq? reg '%r8w) (eq? reg '%r8b) (eq? reg '%xmm8)) 8)
        ((or (eq? reg '%r9)  (eq? reg '%r9d) (eq? reg '%r9w) (eq? reg '%r9b) (eq? reg '%xmm9)) 9)
        ((or (eq? reg '%r10) (eq? reg '%r10d) (eq? reg '%r10w) (eq? reg '%r10b) (eq? reg '%xmm10)) 10)
        ((or (eq? reg '%r11) (eq? reg '%r11d) (eq? reg '%r11w) (eq? reg '%r11b) (eq? reg '%xmm11)) 11)
        ((or (eq? reg '%r12) (eq? reg '%r12d) (eq? reg '%r12w) (eq? reg '%r12b) (eq? reg '%xmm12)) 12)
        ((or (eq? reg '%r13) (eq? reg '%r13d) (eq? reg '%r13w) (eq? reg '%r13b) (eq? reg '%xmm13)) 13)
        ((or (eq? reg '%r14) (eq? reg '%r14d) (eq? reg '%r14w) (eq? reg '%r14b) (eq? reg '%xmm14)) 14)
        ((or (eq? reg '%r15) (eq? reg '%r15d) (eq? reg '%r15w) (eq? reg '%r15b) (eq? reg '%xmm15)) 15)
        (else #f)))

    (define (reg-id-checked reg)
      (let ((id (reg-id reg)))
        (if id
            id
            (error "x86-64-encode: unknown register operand" reg))))

    (define (reg-low3 reg)
      (logand (reg-id-checked reg) 7))

    (define (reg-is-ext? reg)
      (>= (reg-id-checked reg) 8))

    (define (reg-is-xmm? reg)
      (and (symbol? reg)
           (let ((s (symbol->string reg)))
             (and (>= (string-length s) 4)
                  (string=? (substring s 0 4) "%xmm")))))

    ;; REX prefix: 0x40 | (W << 3) | (R << 2) | (X << 1) | B
    (define (emit-rex! buf w r x b)
      (let ((byte (logior #x40
                          (if w 8 0)
                          (if r 4 0)
                          (if x 2 0)
                          (if b 1 0))))
        (asm-buf-emit-u8! buf byte)))

    (define (modrm-byte mod reg-field rm-field)
      (logior (ash (logand mod 3) 6)
              (ash (logand reg-field 7) 3)
              (logand rm-field 7)))

    (define (sib-byte scale-bits index-field base-field)
      (logior (ash (logand scale-bits 3) 6)
              (ash (logand index-field 7) 3)
              (logand base-field 7)))

    (define (fits-s8? val)
      (and (integer? val) (>= val -128) (<= val 127)))

    (define (fits-s32? val)
      (and (integer? val) (>= val -2147483648) (<= val 2147483647)))

    ;; Extract numeric immediate value from LIR operand: (imm N), (imm-tagged N), or integer
    (define (extract-imm op)
      (cond
        ((integer? op) op)
        ((and (pair? op) (eq? (car op) 'imm))
         (let ((v (cadr op)))
           (if (number? v) v (string->number v))))
        ((and (pair? op) (eq? (car op) 'imm-tagged))
         (let ((v (cadr op)))
           (* (if (number? v) v (string->number v)) 16)))
        (else #f)))

    ;; Emit memory operand ModR/M + optional SIB + displacement
    ;; mem-op is (offset disp base [index [scale]])
    (define (emit-mem-modrm! buf ctx reg-field mem-op)
      (let ((args (cdr mem-op)))
        (let ((disp (car args))
              (base (cadr args)))
          (cond
            ;; RIP-relative: (offset label %rip)
            ((eq? base '%rip)
             (asm-buf-emit-u8! buf (modrm-byte 0 reg-field 5))
             (let ((patch-off (asm-buf-pos buf)))
               (asm-buf-emit-u32! buf 0)
               (if (symbol? disp)
                   (asm-context-add-patch! ctx patch-off (asm-buf-pos buf) disp 4)
                   (asm-context-add-reloc! ctx patch-off disp 'R_X86_64_PC32 -4))))

            ;; Standard base + displacement: (offset disp base)
            ((null? (cddr args))
             (let* ((base-id (reg-id-checked base))
                    (base-low (logand base-id 7))
                    (need-sib? (= base-low 4)) ;; %rsp or %r12 requires SIB
                    (zero-disp? (and (= disp 0) (not (= base-low 5)))) ;; %rbp/%r13 requires disp8=0
                    (mod (cond
                           (zero-disp? 0)
                           ((fits-s8? disp) 1)
                           (else 2))))
               (asm-buf-emit-u8! buf (modrm-byte mod reg-field (if need-sib? 4 base-low)))
               (if need-sib?
                   (asm-buf-emit-u8! buf (sib-byte 0 4 4)) ;; scale=1, index=none(4), base=rsp(4)
                   #f)
               (cond
                 (zero-disp? #f)
                 ((= mod 1) (asm-buf-emit-u8! buf disp))
                 (else (asm-buf-emit-u32! buf disp)))))

            ;; Indexed SIB: (offset disp base index [scale])
            (else
             (let* ((index (caddr args))
                    (scale (if (null? (cdddr args)) 1 (car (cdddr args))))
                    (scale-bits (cond ((= scale 1) 0) ((= scale 2) 1) ((= scale 4) 2) ((= scale 8) 3) (else 0)))
                    (base-low (reg-low3 base))
                    (index-low (reg-low3 index))
                    (zero-disp? (and (= disp 0) (not (= base-low 5))))
                    (mod (cond
                           (zero-disp? 0)
                           ((fits-s8? disp) 1)
                           (else 2))))
               (asm-buf-emit-u8! buf (modrm-byte mod reg-field 4))
               (asm-buf-emit-u8! buf (sib-byte scale-bits index-low base-low))
               (cond
                 (zero-disp? #f)
                 ((= mod 1) (asm-buf-emit-u8! buf disp))
                 (else (asm-buf-emit-u32! buf disp)))))))))

    ;; Helper to emit REX for (reg, mem) or (mem, reg)
    (define (emit-rex-mem! buf w reg mem-op)
      (let* ((args (cdr mem-op))
             (base (cadr args))
             (index (if (null? (cddr args)) #f (caddr args)))
             (r (reg-is-ext? reg))
             (b (and (symbol? base) (not (eq? base '%rip)) (reg-is-ext? base)))
             (x (and index (symbol? index) (reg-is-ext? index))))
        (if (or w r x b)
            (emit-rex! buf w r x b)
            #f)))

    ;; ========================================================================
    ;; 4. Core Instruction Encoder
    ;; ========================================================================
    (define (encode-x86-64-insn! buf ctx insn)
      (let ((op (car insn)))
        (cond
          ;; Labels, comments, DWARF directives
          ((eq? op 'label)
           (asm-context-define-label! ctx (cadr insn) (asm-buf-pos buf)))
          ((eq? op 'loc)
           (asm-context-add-loc! ctx (asm-buf-pos buf) (cadr insn) (caddr insn) (cadddr insn)))
          ((or (eq? op 'comment) (eq? op 'file) (eq? op 'cfi))
           #f)

          ;; Raw assembly snippet fallback
          ((eq? op 'raw)
           (encode-raw-snippet! buf ctx (cadr insn)))

          ;; Zero-operand instructions
          ((eq? op 'ret)
           (asm-buf-emit-u8! buf #xc3))
          ((eq? op 'leave)
           (asm-buf-emit-u8! buf #xc9))
          ((eq? op 'cqto)
           (asm-buf-emit-u8! buf #x48)
           (asm-buf-emit-u8! buf #x99))
          ((eq? op 'cld)
           (asm-buf-emit-u8! buf #xfc))
          ((eq? op 'std)
           (asm-buf-emit-u8! buf #xfd))
          ((eq? op 'rdtsc)
           (asm-buf-emit-u8! buf #x0f)
           (asm-buf-emit-u8! buf #x31))
          ((eq? op 'pause)
           (asm-buf-emit-u8! buf #xf3)
           (asm-buf-emit-u8! buf #x90))
          ((eq? op 'mfence)
           (asm-buf-emit-u8! buf #x0f)
           (asm-buf-emit-u8! buf #xae)
           (asm-buf-emit-u8! buf #xf0))
          ((eq? op 'sfence)
           (asm-buf-emit-u8! buf #x0f)
           (asm-buf-emit-u8! buf #xae)
           (asm-buf-emit-u8! buf #xf8))
          ((eq? op 'lfence)
           (asm-buf-emit-u8! buf #x0f)
           (asm-buf-emit-u8! buf #xae)
           (asm-buf-emit-u8! buf #xe8))
          ((eq? op 'cli)
           (asm-buf-emit-u8! buf #xfa))
          ((eq? op 'sti)
           (asm-buf-emit-u8! buf #xfb))
          ((eq? op 'pushfq)
           (asm-buf-emit-u8! buf #x9c))
          ((eq? op 'popfq)
           (asm-buf-emit-u8! buf #x9d))
          ((and (eq? op 'rep) (eq? (cadr insn) 'stosq))
           (asm-buf-emit-u8! buf #xf3)
           (asm-buf-emit-u8! buf #x48)
           (asm-buf-emit-u8! buf #xab))
          ((and (eq? op 'rep) (eq? (cadr insn) 'movsq))
           (asm-buf-emit-u8! buf #xf3)
           (asm-buf-emit-u8! buf #x48)
           (asm-buf-emit-u8! buf #xa5))
          ((and (eq? op 'rep) (eq? (cadr insn) 'movsb))
           (asm-buf-emit-u8! buf #xf3)
           (asm-buf-emit-u8! buf #xa4))
          ((and (eq? op 'rep) (eq? (cadr insn) 'stosb))
           (asm-buf-emit-u8! buf #xf3)
           (asm-buf-emit-u8! buf #xaa))

          ;; Single-operand stack & unary ops
          ((eq? op 'pushq)
           (let ((src (cadr insn)))
             (if (symbol? src)
                 (begin
                   (if (reg-is-ext? src)
                       (emit-rex! buf #f #f #f #t)
                       #f)
                   (asm-buf-emit-u8! buf (+ #x50 (reg-low3 src))))
                 (let ((imm (extract-imm src)))
                   (if (fits-s8? imm)
                       (begin
                         (asm-buf-emit-u8! buf #x6a)
                         (asm-buf-emit-u8! buf imm))
                       (begin
                         (asm-buf-emit-u8! buf #x68)
                         (asm-buf-emit-u32! buf imm)))))))

          ((eq? op 'popq)
           (let ((dst (cadr insn)))
             (if (reg-is-ext? dst)
                 (emit-rex! buf #f #f #f #t)
                 #f)
             (asm-buf-emit-u8! buf (+ #x58 (reg-low3 dst)))))

          ((or (eq? op 'negq) (eq? op 'notq) (eq? op 'idivq) (eq? op 'incq) (eq? op 'decq))
           (let* ((dst (cadr insn))
                  (is-incdec? (or (eq? op 'incq) (eq? op 'decq)))
                  (opc (if is-incdec? #xff #xf7))
                  (ext-digit (cond
                               ((eq? op 'incq)  0)
                               ((eq? op 'decq)  1)
                               ((eq? op 'notq)  2)
                               ((eq? op 'negq)  3)
                               ((eq? op 'idivq) 7))))
             (emit-rex! buf #t #f #f (reg-is-ext? dst))
             (asm-buf-emit-u8! buf opc)
             (asm-buf-emit-u8! buf (modrm-byte 3 ext-digit (reg-low3 dst)))))

          ;; Setcc byte instructions
          ((memq op '(sete setne setl setle setg setge setb setbe seta setae setp setnp))
           (let* ((dst (cadr insn))
                  (cc-byte (cond
                             ((eq? op 'sete)  #x94)
                             ((eq? op 'setne) #x95)
                             ((eq? op 'setl)  #x9c)
                             ((eq? op 'setle) #x9e)
                             ((eq? op 'setg)  #x9f)
                             ((eq? op 'setge) #x9d)
                             ((eq? op 'setb)  #x92)
                             ((eq? op 'setbe) #x96)
                             ((eq? op 'seta)  #x97)
                             ((eq? op 'setae) #x93)
                             ((eq? op 'setp)  #x9a)
                             ((eq? op 'setnp) #x9b))))
             (if (or (reg-is-ext? dst) (>= (reg-id dst) 4))
                 (emit-rex! buf #f #f #f (reg-is-ext? dst))
                 #f)
             (asm-buf-emit-u8! buf #x0f)
             (asm-buf-emit-u8! buf cc-byte)
             (asm-buf-emit-u8! buf (modrm-byte 3 0 (reg-low3 dst)))))

          ;; Conditional Move instructions (cmovcc)
          ((memq op '(cmove cmovz cmovne cmovnz cmovl cmovle cmovg cmovge cmovb cmovbe cmova cmovae))
           (let* ((src (cadr insn))
                  (dst (caddr insn))
                  (cc-byte (cond
                             ((or (eq? op 'cmove) (eq? op 'cmovz))   #x44)
                             ((or (eq? op 'cmovne) (eq? op 'cmovnz)) #x45)
                             ((eq? op 'cmovl)  #x4c)
                             ((eq? op 'cmovle) #x4e)
                             ((eq? op 'cmovg)  #x4f)
                             ((eq? op 'cmovge) #x4d)
                             ((eq? op 'cmovb)  #x42)
                             ((eq? op 'cmovbe) #x46)
                             ((eq? op 'cmova)  #x47)
                             ((eq? op 'cmovae) #x43))))
             (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
             (asm-buf-emit-u8! buf #x0f)
             (asm-buf-emit-u8! buf cc-byte)
             (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src)))))

          ;; Branches (jmp / jcc)
          ((eq? op 'jmp)
           (let ((target (cadr insn)))
             (if (and (symbol? target) (reg-id target))
                 (begin
                   (if (reg-is-ext? target)
                       (emit-rex! buf #f #f #f #t)
                       #f)
                   (asm-buf-emit-u8! buf #xff)
                   (asm-buf-emit-u8! buf (modrm-byte 3 4 (reg-low3 target))))
                 (let ((known-off (asm-context-lookup-label ctx target)))
                   (if (and known-off (fits-s8? (- known-off (+ (asm-buf-pos buf) 2))))
                       (begin
                         (asm-buf-emit-u8! buf #xeb)
                         (asm-buf-emit-u8! buf (- known-off (+ (asm-buf-pos buf) 1))))
                       (begin
                         (asm-buf-emit-u8! buf #xe9)
                         (let ((patch-off (asm-buf-pos buf)))
                           (asm-buf-emit-u32! buf 0)
                           (asm-context-add-patch! ctx patch-off (asm-buf-pos buf) target 4))))))))

          ((memq op '(je jz jne jnz jl jle jg jge jb jbe ja jae jo jno js jns jp jnp))
           (let* ((target (cadr insn))
                  (cc-code (cond
                             ((or (eq? op 'jo))  0)
                             ((or (eq? op 'jno)) 1)
                             ((or (eq? op 'jb))  2)
                             ((or (eq? op 'jae)) 3)
                             ((or (eq? op 'je) (eq? op 'jz)) 4)
                             ((or (eq? op 'jne) (eq? op 'jnz)) 5)
                             ((or (eq? op 'jbe)) 6)
                             ((or (eq? op 'ja))  7)
                             ((or (eq? op 'js))  8)
                             ((or (eq? op 'jns)) 9)
                             ((or (eq? op 'jp))  10)
                             ((or (eq? op 'jnp)) 11)
                             ((or (eq? op 'jl))  12)
                             ((or (eq? op 'jge)) 13)
                             ((or (eq? op 'jle)) 14)
                             ((or (eq? op 'jg))  15)))
                  (known-off (asm-context-lookup-label ctx target)))
             (if (and known-off (fits-s8? (- known-off (+ (asm-buf-pos buf) 2))))
                 (begin
                   (asm-buf-emit-u8! buf (+ #x70 cc-code))
                   (asm-buf-emit-u8! buf (- known-off (+ (asm-buf-pos buf) 1))))
                 (begin
                   (asm-buf-emit-u8! buf #x0f)
                   (asm-buf-emit-u8! buf (+ #x80 cc-code))
                   (let ((patch-off (asm-buf-pos buf)))
                     (asm-buf-emit-u32! buf 0)
                     (asm-context-add-patch! ctx patch-off (asm-buf-pos buf) target 4))))))

          ;; Procedure Call
          ((eq? op 'call)
           (let ((target (cadr insn)))
             (if (and (symbol? target) (reg-id target))
                 (begin
                   (if (reg-is-ext? target)
                       (emit-rex! buf #f #f #f #t)
                       #f)
                   (asm-buf-emit-u8! buf #xff)
                   (asm-buf-emit-u8! buf (modrm-byte 3 2 (reg-low3 target))))
                 (begin
                   (asm-buf-emit-u8! buf #xe8)
                   (let ((patch-off (asm-buf-pos buf)))
                     (asm-buf-emit-u32! buf 0)
                     (let ((sym (if (string? target) (string->symbol target) target)))
                       (asm-context-add-patch! ctx patch-off (asm-buf-pos buf) sym 4)))))))

          ;; Data Movement: movq, movl, movw, movb, movzbq, movzwq, movsbq, movswq, movslq
          ((eq? op 'movq)
           (encode-movq! buf ctx (cadr insn) (caddr insn)))
          ((eq? op 'movl)
           (encode-movl! buf ctx (cadr insn) (caddr insn)))
          ((eq? op 'movw)
           (encode-movw! buf ctx (cadr insn) (caddr insn)))
          ((eq? op 'movb)
           (encode-movb! buf ctx (cadr insn) (caddr insn)))
          ((eq? op 'movzbq)
           (encode-movx64! buf ctx (cadr insn) (caddr insn) #xb6))
          ((eq? op 'movzwq)
           (encode-movx64! buf ctx (cadr insn) (caddr insn) #xb7))
          ((eq? op 'movsbq)
           (encode-movx64! buf ctx (cadr insn) (caddr insn) #xbe))
          ((eq? op 'movswq)
           (encode-movx64! buf ctx (cadr insn) (caddr insn) #xbf))
          ((eq? op 'movslq)
           (let ((src (cadr insn)) (dst (caddr insn)))
             (if (symbol? src)
                 (begin
                   (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
                   (asm-buf-emit-u8! buf #x63)
                   (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src))))
                 (begin
                   (emit-rex-mem! buf #t dst src)
                   (asm-buf-emit-u8! buf #x63)
                   (emit-mem-modrm! buf ctx (reg-low3 dst) src)))))

          ;; Load Effective Address: leaq (offset disp base) dst
          ((eq? op 'leaq)
           (let ((src (cadr insn)) (dst (caddr insn)))
             (emit-rex-mem! buf #t dst src)
             (asm-buf-emit-u8! buf #x8d)
             (emit-mem-modrm! buf ctx (reg-low3 dst) src)))

          ;; Standard ALU Binary Operations: addq, subq, andq, orq, xorq, cmpq
          ((memq op '(addq subq andq orq xorq cmpq))
           (encode-alu64! buf ctx op (cadr insn) (caddr insn)))

          ;; 8-bit ALU Operations: orb, andb, xorb, cmpb
          ((memq op '(orb andb xorb cmpb))
           (let* ((src (cadr insn))
                  (dst (caddr insn))
                  (imm (extract-imm src))
                  (opc (cond ((eq? op 'orb) #x08)
                             ((eq? op 'andb) #x20)
                             ((eq? op 'xorb) #x30)
                             ((eq? op 'cmpb) #x38)))
                  (ext-digit (cond ((eq? op 'orb) 1)
                                   ((eq? op 'andb) 4)
                                   ((eq? op 'xorb) 6)
                                   ((eq? op 'cmpb) 7))))
             (if imm
                 (begin
                   (if (or (reg-is-ext? dst) (>= (reg-id dst) 4))
                       (emit-rex! buf #f #f #f (reg-is-ext? dst))
                       #f)
                   (asm-buf-emit-u8! buf #x80)
                   (asm-buf-emit-u8! buf (modrm-byte 3 ext-digit (reg-low3 dst)))
                   (asm-buf-emit-u8! buf imm))
                 (begin
                   (if (or (reg-is-ext? src) (reg-is-ext? dst) (>= (reg-id src) 4) (>= (reg-id dst) 4))
                       (emit-rex! buf #f (reg-is-ext? src) #f (reg-is-ext? dst))
                       #f)
                   (asm-buf-emit-u8! buf opc)
                   (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst)))))))

          ;; 32-bit comparison: cmpl
          ((eq? op 'cmpl)
           (let ((src (cadr insn)) (dst (caddr insn)))
             (let ((imm (extract-imm src)))
               (if imm
                   (begin
                     (if (reg-is-ext? dst) (emit-rex! buf #f #f #f #t) #f)
                     (if (fits-s8? imm)
                         (begin
                           (asm-buf-emit-u8! buf #x83)
                           (asm-buf-emit-u8! buf (modrm-byte 3 7 (reg-low3 dst)))
                           (asm-buf-emit-u8! buf imm))
                         (begin
                           (asm-buf-emit-u8! buf #x81)
                           (asm-buf-emit-u8! buf (modrm-byte 3 7 (reg-low3 dst)))
                           (asm-buf-emit-u32! buf imm))))
                   (begin
                     (if (or (reg-is-ext? src) (reg-is-ext? dst))
                         (emit-rex! buf #f (reg-is-ext? src) #f (reg-is-ext? dst))
                         #f)
                     (asm-buf-emit-u8! buf #x39)
                     (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst))))))))

          ;; Bitwise Test: testq, testb
          ((eq? op 'testq)
           (let ((src (cadr insn)) (dst (caddr insn)))
             (let ((imm (extract-imm src)))
               (if imm
                   (begin
                     (emit-rex! buf #t #f #f (reg-is-ext? dst))
                     (asm-buf-emit-u8! buf #xf7)
                     (asm-buf-emit-u8! buf (modrm-byte 3 0 (reg-low3 dst)))
                     (asm-buf-emit-u32! buf imm))
                   (begin
                     (emit-rex! buf #t (reg-is-ext? src) #f (reg-is-ext? dst))
                     (asm-buf-emit-u8! buf #x85)
                     (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst))))))))

          ((eq? op 'testb)
           (let ((src (cadr insn)) (dst (caddr insn)))
             (let ((imm (extract-imm src)))
               (if imm
                   (begin
                     (if (or (reg-is-ext? dst) (>= (reg-id dst) 4))
                         (emit-rex! buf #f #f #f (reg-is-ext? dst))
                         #f)
                     (asm-buf-emit-u8! buf #xf6)
                     (asm-buf-emit-u8! buf (modrm-byte 3 0 (reg-low3 dst)))
                     (asm-buf-emit-u8! buf imm))
                   (begin
                     (if (or (reg-is-ext? src) (reg-is-ext? dst) (>= (reg-id src) 4) (>= (reg-id dst) 4))
                         (emit-rex! buf #f (reg-is-ext? src) #f (reg-is-ext? dst))
                         #f)
                     (asm-buf-emit-u8! buf #x84)
                     (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst))))))))

          ;; Multiplication: imulq src, dst OR imulq imm, src, dst
          ((eq? op 'imulq)
           (if (= (length insn) 4)
               (let* ((imm-op (cadr insn))
                      (src (caddr insn))
                      (dst (cadddr insn))
                      (imm (extract-imm imm-op)))
                 (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
                 (if (fits-s8? imm)
                     (begin
                       (asm-buf-emit-u8! buf #x6b)
                       (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src)))
                       (asm-buf-emit-u8! buf imm))
                     (begin
                       (asm-buf-emit-u8! buf #x69)
                       (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src)))
                       (asm-buf-emit-u32! buf imm))))
               (let ((src (cadr insn)) (dst (caddr insn)))
                 (let ((imm (extract-imm src)))
                   (if imm
                       (begin
                         (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? dst))
                         (if (fits-s8? imm)
                             (begin
                               (asm-buf-emit-u8! buf #x6b)
                               (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 dst)))
                               (asm-buf-emit-u8! buf imm))
                             (begin
                               (asm-buf-emit-u8! buf #x69)
                               (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 dst)))
                               (asm-buf-emit-u32! buf imm))))
                       (if (symbol? src)
                           (begin
                             (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
                             (asm-buf-emit-u8! buf #x0f)
                             (asm-buf-emit-u8! buf #xaf)
                             (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src))))
                           (begin
                         (emit-rex-mem! buf #t dst src)
                         (asm-buf-emit-u8! buf #x0f)
                         (asm-buf-emit-u8! buf #xaf)
                         (emit-mem-modrm! buf ctx (reg-low3 dst) src))))))))

          ;; Shifts: salq / shlq, sarq, shrq
          ((memq op '(salq shlq sarq shrq))
           (let* ((src (cadr insn))
                  (dst (caddr insn))
                  (ext-digit (cond
                               ((or (eq? op 'salq) (eq? op 'shlq)) 4)
                               ((eq? op 'shrq) 5)
                               ((eq? op 'sarq) 7)))
                  (imm (extract-imm src)))
             (emit-rex! buf #t #f #f (reg-is-ext? dst))
             (if imm
                 (if (= imm 1)
                     (begin
                       (asm-buf-emit-u8! buf #xd1)
                       (asm-buf-emit-u8! buf (modrm-byte 3 ext-digit (reg-low3 dst))))
                     (begin
                       (asm-buf-emit-u8! buf #xc1)
                       (asm-buf-emit-u8! buf (modrm-byte 3 ext-digit (reg-low3 dst)))
                       (asm-buf-emit-u8! buf imm)))
                 ;; Shift by %cl
                 (begin
                   (asm-buf-emit-u8! buf #xd3)
                   (asm-buf-emit-u8! buf (modrm-byte 3 ext-digit (reg-low3 dst)))))))

          ;; SSE2 Scalar Double-Precision Floating Point Operations
          ((memq op '(movsd addsd subsd mulsd divsd sqrtsd ucomisd cvtsi2sdq cvttsd2siq xorpd andpd))
           (encode-sse2! buf ctx op (cadr insn) (caddr insn)))

          (else
           (error "Unsupported instruction in x86-64 binary encoder" insn)))))

    ;; ========================================================================
    ;; 5. Specialized Instruction Encoders (movq, movl, movb, ALU64, SSE2, raw)
    ;; ========================================================================
    (define (encode-movq! buf ctx src dst)
      (cond
        ((and (extract-imm src) (symbol? dst))
         (let ((imm (extract-imm src)))
           (if (fits-s32? imm)
               (begin
                 (emit-rex! buf #t #f #f (reg-is-ext? dst))
                 (asm-buf-emit-u8! buf #xc7)
                 (asm-buf-emit-u8! buf (modrm-byte 3 0 (reg-low3 dst)))
                 (asm-buf-emit-u32! buf imm))
               (begin
                 (emit-rex! buf #t #f #f (reg-is-ext? dst))
                 (asm-buf-emit-u8! buf (+ #xb8 (reg-low3 dst)))
                 (asm-buf-emit-u64! buf imm)))))

        ((and (extract-imm src) (pair? dst))
         (let ((imm (extract-imm src)))
           (emit-rex-mem! buf #t '%rax dst)
           (asm-buf-emit-u8! buf #xc7)
           (emit-mem-modrm! buf ctx 0 dst)
           (asm-buf-emit-u32! buf imm)))

        ((and (symbol? src) (symbol? dst))
         (if (or (reg-is-xmm? src) (reg-is-xmm? dst))
             (encode-sse2-movq! buf src dst)
             (begin
               (emit-rex! buf #t (reg-is-ext? src) #f (reg-is-ext? dst))
               (asm-buf-emit-u8! buf #x89)
               (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst))))))

        ((and (pair? src) (symbol? dst))
         (emit-rex-mem! buf #t dst src)
         (asm-buf-emit-u8! buf #x8b)
         (emit-mem-modrm! buf ctx (reg-low3 dst) src))

        ((and (symbol? src) (pair? dst))
         (emit-rex-mem! buf #t src dst)
         (asm-buf-emit-u8! buf #x89)
         (emit-mem-modrm! buf ctx (reg-low3 src) dst))

        (else
         (error "Invalid operands for movq" (list src dst)))))

    (define (encode-movl! buf ctx src dst)
      (let ((imm (extract-imm src)))
        (cond
          ((and imm (symbol? dst))
           (if (reg-is-ext? dst) (emit-rex! buf #f #f #f #t) #f)
           (asm-buf-emit-u8! buf (+ #xb8 (reg-low3 dst)))
           (asm-buf-emit-u32! buf imm))
          ((and (symbol? src) (symbol? dst))
           (if (or (reg-is-ext? src) (reg-is-ext? dst))
               (emit-rex! buf #f (reg-is-ext? src) #f (reg-is-ext? dst))
               #f)
           (asm-buf-emit-u8! buf #x89)
           (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst))))
          ((and (pair? src) (symbol? dst))
           (emit-rex-mem! buf #f dst src)
           (asm-buf-emit-u8! buf #x8b)
           (emit-mem-modrm! buf ctx (reg-low3 dst) src))
          ((and (symbol? src) (pair? dst))
           (emit-rex-mem! buf #f src dst)
           (asm-buf-emit-u8! buf #x89)
           (emit-mem-modrm! buf ctx (reg-low3 src) dst))
          (else
           (error "Invalid operands for movl" (list src dst))))))

    (define (encode-movx64! buf ctx src dst ext-opcode)
      (if (symbol? src)
          (begin
            (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
            (asm-buf-emit-u8! buf #x0f)
            (asm-buf-emit-u8! buf ext-opcode)
            (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src))))
          (begin
            (emit-rex-mem! buf #t dst src)
            (asm-buf-emit-u8! buf #x0f)
            (asm-buf-emit-u8! buf ext-opcode)
            (emit-mem-modrm! buf ctx (reg-low3 dst) src))))

    (define (encode-movw! buf ctx src dst)
      (cond
        ((and (symbol? src) (pair? dst))
         (asm-buf-emit-u8! buf #x66)
         (emit-rex-mem! buf #f src dst)
         (asm-buf-emit-u8! buf #x89)
         (emit-mem-modrm! buf ctx (reg-low3 src) dst))
        ((and (pair? src) (symbol? dst))
         (asm-buf-emit-u8! buf #x66)
         (emit-rex-mem! buf #f dst src)
         (asm-buf-emit-u8! buf #x8b)
         (emit-mem-modrm! buf ctx (reg-low3 dst) src))
        (else
         (error "Invalid operands for movw" (list src dst)))))

    (define (encode-movb! buf ctx src dst)
      (let ((imm (extract-imm src)))
        (cond
          ;; movb $imm8, disp(%base...)
          ((and imm (pair? dst))
           (emit-rex-mem! buf #f '%rax dst)
           (asm-buf-emit-u8! buf #xc6)
           (emit-mem-modrm! buf ctx 0 dst)
           (asm-buf-emit-u8! buf imm))
          ;; movb %reg, disp(%base...)
          ((and (symbol? src) (pair? dst))
           (emit-rex-mem! buf #f src dst)
           (asm-buf-emit-u8! buf #x88)
           (emit-mem-modrm! buf ctx (reg-low3 src) dst))
          ;; movb disp(%base...), %reg
          ((and (pair? src) (symbol? dst))
           (emit-rex-mem! buf #f dst src)
           (asm-buf-emit-u8! buf #x8a)
           (emit-mem-modrm! buf ctx (reg-low3 dst) src))
          (else
           (error "Invalid operands for movb" (list src dst))))))

    (define (encode-alu64! buf ctx op src dst)
      (let* ((op-info (cond
                        ((eq? op 'addq) '(0 #x01 #x03))
                        ((eq? op 'orq)  '(1 #x09 #x0b))
                        ((eq? op 'andq) '(4 #x21 #x23))
                        ((eq? op 'subq) '(5 #x29 #x2b))
                        ((eq? op 'xorq) '(6 #x31 #x33))
                        ((eq? op 'cmpq) '(7 #x39 #x3b))))
             (ext-digit (car op-info))
             (r2m-opcode (cadr op-info))
             (m2r-opcode (caddr op-info))
             (imm (extract-imm src)))
        (cond
          ((and imm (symbol? dst))
           (emit-rex! buf #t #f #f (reg-is-ext? dst))
           (if (fits-s8? imm)
               (begin
                 (asm-buf-emit-u8! buf #x83)
                 (asm-buf-emit-u8! buf (modrm-byte 3 ext-digit (reg-low3 dst)))
                 (asm-buf-emit-u8! buf imm))
               (begin
                 (asm-buf-emit-u8! buf #x81)
                 (asm-buf-emit-u8! buf (modrm-byte 3 ext-digit (reg-low3 dst)))
                 (asm-buf-emit-u32! buf imm))))

          ((and (symbol? src) (symbol? dst))
           (emit-rex! buf #t (reg-is-ext? src) #f (reg-is-ext? dst))
           (asm-buf-emit-u8! buf r2m-opcode)
           (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst))))

          ((and (pair? src) (symbol? dst))
           (emit-rex-mem! buf #t dst src)
           (asm-buf-emit-u8! buf m2r-opcode)
           (emit-mem-modrm! buf ctx (reg-low3 dst) src))

          ((and (symbol? src) (pair? dst))
           (emit-rex-mem! buf #t src dst)
           (asm-buf-emit-u8! buf r2m-opcode)
           (emit-mem-modrm! buf ctx (reg-low3 src) dst))

          (else
           (error "Invalid operands for ALU64" (list op src dst))))))

    (define (encode-sse2-movq! buf src dst)
      (if (reg-is-xmm? dst)
          (begin
            (asm-buf-emit-u8! buf #x66)
            (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
            (asm-buf-emit-u8! buf #x0f)
            (asm-buf-emit-u8! buf #x6e)
            (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src))))
          (begin
            (asm-buf-emit-u8! buf #x66)
            (emit-rex! buf #t (reg-is-ext? src) #f (reg-is-ext? dst))
            (asm-buf-emit-u8! buf #x0f)
            (asm-buf-emit-u8! buf #x7e)
            (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 src) (reg-low3 dst))))))

    (define (encode-sse2! buf ctx op src dst)
      (cond
        ((eq? op 'movsd)
         (cond
           ((and (symbol? src) (symbol? dst))
            (asm-buf-emit-u8! buf #xf2)
            (if (or (reg-is-ext? dst) (reg-is-ext? src))
                (emit-rex! buf #f (reg-is-ext? dst) #f (reg-is-ext? src))
                #f)
            (asm-buf-emit-u8! buf #x0f)
            (asm-buf-emit-u8! buf #x10)
            (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src))))
           ((and (pair? src) (symbol? dst))
            (asm-buf-emit-u8! buf #xf2)
            (emit-rex-mem! buf #f dst src)
            (asm-buf-emit-u8! buf #x0f)
            (asm-buf-emit-u8! buf #x10)
            (emit-mem-modrm! buf ctx (reg-low3 dst) src))
           ((and (symbol? src) (pair? dst))
            (asm-buf-emit-u8! buf #xf2)
            (emit-rex-mem! buf #f src dst)
            (asm-buf-emit-u8! buf #x0f)
            (asm-buf-emit-u8! buf #x11)
            (emit-mem-modrm! buf ctx (reg-low3 src) dst))))

        ((memq op '(addsd subsd mulsd divsd sqrtsd))
         (let ((opc (cond
                      ((eq? op 'addsd)  #x58)
                      ((eq? op 'subsd)  #x5c)
                      ((eq? op 'mulsd)  #x59)
                      ((eq? op 'divsd)  #x5e)
                      ((eq? op 'sqrtsd) #x51))))
           (asm-buf-emit-u8! buf #xf2)
           (if (or (reg-is-ext? dst) (and (symbol? src) (reg-is-ext? src)))
               (emit-rex! buf #f (reg-is-ext? dst) #f (and (symbol? src) (reg-is-ext? src)))
               #f)
           (asm-buf-emit-u8! buf #x0f)
           (asm-buf-emit-u8! buf opc)
           (if (symbol? src)
               (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src)))
               (emit-mem-modrm! buf ctx (reg-low3 dst) src))))

        ((memq op '(ucomisd xorpd andpd))
         (let ((opc (cond
                      ((eq? op 'ucomisd) #x2e)
                      ((eq? op 'xorpd)   #x57)
                      ((eq? op 'andpd)   #x54))))
           (asm-buf-emit-u8! buf #x66)
           (if (or (reg-is-ext? dst) (reg-is-ext? src))
               (emit-rex! buf #f (reg-is-ext? dst) #f (reg-is-ext? src))
               #f)
           (asm-buf-emit-u8! buf #x0f)
           (asm-buf-emit-u8! buf opc)
           (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src)))))

        ((eq? op 'cvtsi2sdq)
         (asm-buf-emit-u8! buf #xf2)
         (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x2a)
         (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src))))

        ((eq? op 'cvttsd2siq)
         (asm-buf-emit-u8! buf #xf2)
         (emit-rex! buf #t (reg-is-ext? dst) #f (reg-is-ext? src))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x2c)
         (asm-buf-emit-u8! buf (modrm-byte 3 (reg-low3 dst) (reg-low3 src))))))

    (define (string-starts-with? str prefix)
      (and (>= (string-length str) (string-length prefix))
           (string=? (substring str 0 (string-length prefix)) prefix)))

    (define (string-find-char str ch)
      (let ((len (string-length str)))
        (let loop ((i 0))
          (cond
            ((= i len) #f)
            ((char=? (string-ref str i) ch) i)
            (else (loop (+ i 1)))))))

    (define (string-trim str)
      (let ((len (string-length str)))
        (let loop ((start 0))
          (if (= start len)
              ""
              (let ((c (string-ref str start)))
                (if (or (char=? c #\space) (char=? c #\newline) (char=? c #\return) (char=? c #\tab))
                    (loop (+ start 1))
                    (let rloop ((end len))
                      (let ((c2 (string-ref str (- end 1))))
                        (if (or (char=? c2 #\space) (char=? c2 #\newline) (char=? c2 #\return) (char=? c2 #\tab))
                            (rloop (- end 1))
                            (substring str start end))))))))))

    (define (parse-seg-prefix+off s)
      (let ((t (string-trim s)))
        (and (or (string-starts-with? t "%gs:")
                 (string-starts-with? t "%fs:"))
             (let ((off (string->number (substring t 4 (string-length t)) 10)))
               (and off (cons (substring t 0 3) off))))))

    (define (parse-raw-seg-mem32 str)
      (let ((t (string-trim str)))
        (cond
          ((string-starts-with? t "cmpl $0, ")
           (let ((p (parse-seg-prefix+off (substring t 9 (string-length t)))))
             (and p (list 'cmpl0 (car p) (cdr p)))))
          ((string-starts-with? t "movl $")
           (let ((comma (string-find-char t #\,)))
             (and comma
                  (let ((imm (string->number (substring t 6 comma) 10))
                        (p (parse-seg-prefix+off (substring t (+ comma 1) (string-length t)))))
                    (and imm p (list 'movl-imm (car p) (cdr p) imm))))))
          ((string-starts-with? t "movl %eax, ")
           (let ((p (parse-seg-prefix+off (substring t 11 (string-length t)))))
             (and p (list 'movl-store-eax (car p) (cdr p)))))
          ((and (string-starts-with? t "movl %")
                (let ((comma (string-find-char t #\,)))
                  (and comma
                       (string=? (string-trim (substring t (+ comma 1) (string-length t))) "%eax"))))
           (let* ((comma (string-find-char t #\,))
                  (p (parse-seg-prefix+off (substring t 5 comma))))
             (and p (list 'movl-load-eax (car p) (cdr p)))))
          (else #f))))

    (define (parse-raw-seg-movq str)
      (and (or (string-starts-with? str "    movq %gs:")
               (string-starts-with? str "    movq %fs:"))
           (let* ((prefix (substring str 9 12))
                  (rest (substring str 13 (string-length str)))
                  (comma (string-find-char rest #\,)))
             (and comma
                  (let* ((offset-str (string-trim (substring rest 0 comma)))
                         (reg-str (string-trim (substring rest (+ comma 1) (string-length rest))))
                         (offset (string->number offset-str)))
                    (and offset
                         (list 'load prefix offset (string->symbol reg-str))))))))

    (define (parse-raw-seg-movq-store str)
      (and (string-starts-with? str "    movq %rax, ")
           (let ((p (parse-seg-prefix+off (substring str 15 (string-length str)))))
             (and p (list (car p) (cdr p))))))

    (define (parse-raw-rip-movq str)
      (and (string-starts-with? str "    movq ")
           (let* ((rest (substring str 9 (string-length str)))
                  (rip-idx (let loop ((i 0))
                             (if (> (+ i 7) (string-length rest))
                                 #f
                                 (if (string=? (substring rest i (+ i 7)) "(%rip),")
                                     i
                                     (loop (+ i 1)))))))
             (and rip-idx
                  (let* ((sym-str (string-trim (substring rest 0 rip-idx)))
                         (reg-str (string-trim (substring rest (+ rip-idx 7) (string-length rest)))))
                    (and (not (string=? sym-str ""))
                         (not (string-find-char sym-str #\@))
                         (not (string=? reg-str ""))
                         (list sym-str (string->symbol reg-str))))))))

    (define (parse-raw-rip-leaq str)
      (and (string-starts-with? str "    leaq ")
           (let* ((rest (substring str 9 (string-length str)))
                  (rip-idx (let loop ((i 0))
                             (if (> (+ i 7) (string-length rest))
                                 #f
                                 (if (string=? (substring rest i (+ i 7)) "(%rip),")
                                     i
                                     (loop (+ i 1)))))))
             (and rip-idx
                  (let* ((sym-str (string-trim (substring rest 0 rip-idx)))
                         (reg-str (string-trim (substring rest (+ rip-idx 7) (string-length rest)))))
                    (and (not (string=? sym-str ""))
                         (not (string-find-char sym-str #\@))
                         (not (string=? reg-str ""))
                         (list sym-str (string->symbol reg-str))))))))

    ;; Encodes raw assembly snippets used for TLS / GOTPCREL / thread descriptor accesses
    (define (encode-raw-snippet! buf ctx str)
      (cond
        ((string=? str "    call *-1(%r10)\n")
         ;; 41 ff 52 ff
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #xff)
         (asm-buf-emit-u8! buf #x52)
         (asm-buf-emit-u8! buf #xff))

        ((string=? str "    jmp *-1(%r10)\n")
         ;; 41 ff 62 ff
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #xff)
         (asm-buf-emit-u8! buf #x62)
         (asm-buf-emit-u8! buf #xff))

        ((string=? str "    movq nursery_end_effective@gottpoff(%rip), %r10\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x15)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "nursery_end_effective" 'R_X86_64_GOTTPOFF -4)))

        ((string=? str "    movq %fs:(%r10), %r10\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x4d)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x12))

        ((string=? str "    movq nursery_start@gottpoff(%rip), %r9\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x0d)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "nursery_start" 'R_X86_64_GOTTPOFF -4)))

        ((string=? str "    movq %fs:(%r9), %r9\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x4d)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x09))

        ((string=? str "    movq gc_pending@gottpoff(%rip), %r11\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x1d)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "gc_pending" 'R_X86_64_GOTTPOFF -4)))

        ((string=? str "    movq current_thread_descriptor@gottpoff(%rip), %r11\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x1d)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "current_thread_descriptor" 'R_X86_64_GOTTPOFF -4)))

        ((string=? str "    movq in_c_runtime@gottpoff(%rip), %r11\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x1d)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "in_c_runtime" 'R_X86_64_GOTTPOFF -4)))

        ((string=? str "    movq scheme_entry_frame_size@GOTPCREL(%rip), %rax\n")
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x05)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "scheme_entry_frame_size" 'R_X86_64_GOTPCREL -4)))

        ((string=? str "    movq old_gen_active_start@GOTPCREL(%rip), %r10\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x15)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "old_gen_active_start" 'R_X86_64_GOTPCREL -4)))

        ((string=? str "    movq old_gen_active_end@GOTPCREL(%rip), %r10\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x15)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "old_gen_active_end" 'R_X86_64_GOTPCREL -4)))

        ((string=? str "    movq gc_card_table_biased@GOTPCREL(%rip), %r8\n")
         (asm-buf-emit-u8! buf #x4c)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x05)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "gc_card_table_biased" 'R_X86_64_GOTPCREL -4)))

        ((string=? str "    shll %cl, %r10d\n")
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #xd3)
         (asm-buf-emit-u8! buf #xe2))

        ((string=? str "    testb %r10b, (%r8,%rcx,1)\n")
         (asm-buf-emit-u8! buf #x45)
         (asm-buf-emit-u8! buf #x84)
         (asm-buf-emit-u8! buf #x14)
         (asm-buf-emit-u8! buf #x08))

        ((string=? str "    lock orb %r10b, (%r8,%rcx,1)\n")
         (asm-buf-emit-u8! buf #xf0)
         (asm-buf-emit-u8! buf #x45)
         (asm-buf-emit-u8! buf #x08)
         (asm-buf-emit-u8! buf #x14)
         (asm-buf-emit-u8! buf #x08))

        ((string=? str "    cmpl $0, %fs:(%r11)\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #x83)
         (asm-buf-emit-u8! buf #x3b)
         (asm-buf-emit-u8! buf 0))

        ((string=? str "    movq %fs:(%r11), %r11\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x4d)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x1b))

        ((string=? str "    movl $1, %fs:(%r11)\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #xc7)
         (asm-buf-emit-u8! buf #x03)
         (asm-buf-emit-u32! buf 1))

        ((string=? str "    movl $0, %fs:(%r11)\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #xc7)
         (asm-buf-emit-u8! buf #x03)
         (asm-buf-emit-u32! buf 0))
        ((string=? str "    movl %fs:(%r11), %eax\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x03))
        ((string=? str "    movl %eax, %fs:(%r11)\n")
         (asm-buf-emit-u8! buf #x64)
         (asm-buf-emit-u8! buf #x41)
         (asm-buf-emit-u8! buf #x89)
         (asm-buf-emit-u8! buf #x03))

        ((string=? str "    movq %rbp, 96(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '%rbp (list 'offset thread-offset-last-scheme-rbp '%r11))))
        ((string=? str "    movq %r10, 152(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '%r10 (list 'offset thread-offset-blocking-c-call-return-address '%r11))))
        ((string=? str "    movq %rax, 152(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '%rax (list 'offset thread-offset-blocking-c-call-return-address '%r11))))
        ((string=? str "    movq $0, 96(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '(imm 0) (list 'offset thread-offset-last-scheme-rbp '%r11))))
        ((string=? str "    movq $0, 152(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '(imm 0) (list 'offset thread-offset-blocking-c-call-return-address '%r11))))
        ((string=? str "    movq %rbx, 128(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '%rbx (list 'offset thread-offset-saved-rbx '%r11))))
        ((string=? str "    movq %r12, 136(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '%r12 (list 'offset thread-offset-saved-r12 '%r11))))
        ((string=? str "    movq %r13, 144(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '%r13 (list 'offset thread-offset-saved-r13 '%r11))))
        ((string=? str "    movq %r15, 176(%r11)\n")
         (encode-x86-64-insn! buf ctx (list 'movq '%r15 (list 'offset thread-offset-nursery-free '%r11))))
        ((string=? str "    movq 128(%r11), %rbx\n")
         (encode-x86-64-insn! buf ctx (list 'movq (list 'offset thread-offset-saved-rbx '%r11) '%rbx)))
        ((string=? str "    movq 136(%r11), %r12\n")
         (encode-x86-64-insn! buf ctx (list 'movq (list 'offset thread-offset-saved-r12 '%r11) '%r12)))
        ((string=? str "    movq 144(%r11), %r13\n")
         (encode-x86-64-insn! buf ctx (list 'movq (list 'offset thread-offset-saved-r13 '%r11) '%r13)))
        ((string=? str "    movq 176(%r11), %r15\n")
         (encode-x86-64-insn! buf ctx (list 'movq (list 'offset thread-offset-nursery-free '%r11) '%r15)))
        ((string=? str "    movq 184(%r11), %r14\n")
         (encode-x86-64-insn! buf ctx (list 'movq (list 'offset thread-offset-nursery-end-effective '%r11) '%r14)))

        ((or (string=? str "    rdmsr\n") (string=? str "rdmsr\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x32))

        ((or (string=? str "    wrmsr\n") (string=? str "wrmsr\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x30))

        ((or (string=? str "    swapgs\n") (string=? str "swapgs\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x01)
         (asm-buf-emit-u8! buf #xf8))

        ((or (string=? str "    invlpg (%rax)\n") (string=? str "invlpg (%rax)\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x01)
         (asm-buf-emit-u8! buf #x38))

        ((or (string=? str "    movq %cr2, %rax\n") (string=? str "movq %cr2, %rax\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x20)
         (asm-buf-emit-u8! buf #xd0))

        ((or (string=? str "    movq %cr3, %rax\n") (string=? str "movq %cr3, %rax\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x20)
         (asm-buf-emit-u8! buf #xd8))

        ((or (string=? str "    movq %rax, %cr3\n") (string=? str "movq %rax, %cr3\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x22)
         (asm-buf-emit-u8! buf #xd8))

        ((or (string=? str "    inb %dx, %al\n") (string=? str "inb %dx, %al\n"))
         (asm-buf-emit-u8! buf #xec))

        ((or (string=? str "    outb %al, %dx\n") (string=? str "outb %al, %dx\n"))
         (asm-buf-emit-u8! buf #xee))

        ((or (string=? str "    inw %dx, %ax\n") (string=? str "inw %dx, %ax\n"))
         (asm-buf-emit-u8! buf #x66)
         (asm-buf-emit-u8! buf #xed))

        ((or (string=? str "    outw %ax, %dx\n") (string=? str "outw %ax, %dx\n"))
         (asm-buf-emit-u8! buf #x66)
         (asm-buf-emit-u8! buf #xef))

        ((or (string=? str "    inl %dx, %eax\n") (string=? str "inl %dx, %eax\n"))
         (asm-buf-emit-u8! buf #xed))

        ((or (string=? str "    outl %eax, %dx\n") (string=? str "outl %eax, %dx\n"))
         (asm-buf-emit-u8! buf #xef))

        ((or (string=? str "    pause\n") (string=? str "pause\n"))
         (asm-buf-emit-u8! buf #xf3)
         (asm-buf-emit-u8! buf #x90))

        ((or (string=? str "    mfence\n") (string=? str "mfence\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xae)
         (asm-buf-emit-u8! buf #xf0))

        ((or (string=? str "    sfence\n") (string=? str "sfence\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xae)
         (asm-buf-emit-u8! buf #xf8))

        ((or (string=? str "    lfence\n") (string=? str "lfence\n"))
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xae)
         (asm-buf-emit-u8! buf #xe8))

        ((or (string=? str "    cli\n") (string=? str "cli\n"))
         (asm-buf-emit-u8! buf #xfa))

        ((or (string=? str "    sti\n") (string=? str "sti\n"))
         (asm-buf-emit-u8! buf #xfb))

        ((or (string=? str "    pushfq\n    popq %rax\n") (string=? str "pushfq\npopq %rax\n"))
         (asm-buf-emit-u8! buf #x9c)
         (asm-buf-emit-u8! buf #x58))

        ((or (string=? str "    pushq %rax\n    popfq\n") (string=? str "pushq %rax\npopfq\n"))
         (asm-buf-emit-u8! buf #x50)
         (asm-buf-emit-u8! buf #x9d))

        ((or (string=? str "    pushfq\n") (string=? str "pushfq\n"))
         (asm-buf-emit-u8! buf #x9c))

        ((or (string=? str "    popfq\n") (string=? str "popfq\n"))
         (asm-buf-emit-u8! buf #x9d))

        ((or (string=? str "    xchgq %rax, (%rcx)\n") (string=? str "xchgq %rax, (%rcx)\n"))
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x87)
         (asm-buf-emit-u8! buf #x01))

        ((or (string=? str "    xchgl %eax, (%rcx)\n") (string=? str "xchgl %eax, (%rcx)\n"))
         (asm-buf-emit-u8! buf #x87)
         (asm-buf-emit-u8! buf #x01))

        ((or (string=? str "    lock cmpxchgq %rdx, (%rcx)\n") (string=? str "lock cmpxchgq %rdx, (%rcx)\n"))
         (asm-buf-emit-u8! buf #xf0)
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xb1)
         (asm-buf-emit-u8! buf #x11))

        ((or (string=? str "    lock cmpxchgl %edx, (%rcx)\n") (string=? str "lock cmpxchgl %edx, (%rcx)\n"))
         (asm-buf-emit-u8! buf #xf0)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xb1)
         (asm-buf-emit-u8! buf #x11))

        ((or (string=? str "    lock xaddq %rax, (%rcx)\n") (string=? str "lock xaddq %rax, (%rcx)\n"))
         (asm-buf-emit-u8! buf #xf0)
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xc1)
         (asm-buf-emit-u8! buf #x01))

        ((or (string=? str "    lock xaddl %eax, (%rcx)\n") (string=? str "lock xaddl %eax, (%rcx)\n"))
         (asm-buf-emit-u8! buf #xf0)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xc1)
         (asm-buf-emit-u8! buf #x01))

        ((string=? str "    cmpl $0, gc_pending(%rip)\n")
         (asm-buf-emit-u8! buf #x83)
         (asm-buf-emit-u8! buf #x3d)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-buf-emit-u8! buf 0)
           (asm-context-add-reloc! ctx off "gc_pending" 'R_X86_64_PC32 -5)))

        ((string=? str "    movl $1, in_c_runtime(%rip)\n")
         (asm-buf-emit-u8! buf #xc7)
         (asm-buf-emit-u8! buf #x05)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-buf-emit-u32! buf 1)
           (asm-context-add-reloc! ctx off "in_c_runtime" 'R_X86_64_PC32 -8)))

        ((string=? str "    movl $0, in_c_runtime(%rip)\n")
         (asm-buf-emit-u8! buf #xc7)
         (asm-buf-emit-u8! buf #x05)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "in_c_runtime" 'R_X86_64_PC32 -8)))
        ((string=? str "    movl in_c_runtime(%rip), %eax\n")
         (asm-buf-emit-u8! buf #x8b)
         (asm-buf-emit-u8! buf #x05)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "in_c_runtime" 'R_X86_64_PC32 -4)))
        ((string=? str "    movl %eax, in_c_runtime(%rip)\n")
         (asm-buf-emit-u8! buf #x89)
         (asm-buf-emit-u8! buf #x05)
         (let ((off (asm-buf-pos buf)))
           (asm-buf-emit-u32! buf 0)
           (asm-context-add-reloc! ctx off "in_c_runtime" 'R_X86_64_PC32 -4)))

        ((parse-raw-seg-mem32 str) =>
         (lambda (m)
           (let ((op (car m))
                 (prefix (cadr m))
                 (offset (caddr m)))
             (asm-buf-emit-u8! buf (if (string=? prefix "%gs") #x65 #x64))
             (cond
               ((eq? op 'cmpl0)
                (asm-buf-emit-u8! buf #x83)
                (asm-buf-emit-u8! buf #x3c)
                (asm-buf-emit-u8! buf #x25)
                (asm-buf-emit-u32! buf offset)
                (asm-buf-emit-u8! buf #x00))
               ((eq? op 'movl-imm)
                (asm-buf-emit-u8! buf #xc7)
                (asm-buf-emit-u8! buf #x04)
                (asm-buf-emit-u8! buf #x25)
                (asm-buf-emit-u32! buf offset)
                (asm-buf-emit-u32! buf (cadddr m)))
               ((eq? op 'movl-load-eax)
                (asm-buf-emit-u8! buf #x8b)
                (asm-buf-emit-u8! buf #x04)
                (asm-buf-emit-u8! buf #x25)
                (asm-buf-emit-u32! buf offset))
               ((eq? op 'movl-store-eax)
                (asm-buf-emit-u8! buf #x89)
                (asm-buf-emit-u8! buf #x04)
                (asm-buf-emit-u8! buf #x25)
                (asm-buf-emit-u32! buf offset))))))

        ((parse-raw-seg-movq str) =>
         (lambda (m)
           (let ((prefix (cadr m))
                 (offset (caddr m))
                 (dst (cadddr m)))
             (asm-buf-emit-u8! buf (if (string=? prefix "%gs") #x65 #x64))
             (emit-rex! buf #t (reg-is-ext? dst) #f #f)
             (asm-buf-emit-u8! buf #x8b)
             (asm-buf-emit-u8! buf (modrm-byte 0 (reg-low3 dst) 4))
             (asm-buf-emit-u8! buf #x25)
             (asm-buf-emit-u32! buf offset))))

        ((parse-raw-seg-movq-store str) =>
         (lambda (m)
           (let ((prefix (car m))
                 (offset (cadr m)))
             (asm-buf-emit-u8! buf (if (string=? prefix "%gs") #x65 #x64))
             (emit-rex! buf #t #f #f #f)
             (asm-buf-emit-u8! buf #x89)
             (asm-buf-emit-u8! buf (modrm-byte 0 0 4))
             (asm-buf-emit-u8! buf #x25)
             (asm-buf-emit-u32! buf offset))))

        ((string=? str "    rolw $8, %ax")
         (asm-buf-emit-u8! buf #x66)
         (asm-buf-emit-u8! buf #xc1)
         (asm-buf-emit-u8! buf #xc0)
         (asm-buf-emit-u8! buf #x08))

        ((string=? str "    movzwq %ax, %rax")
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xb7)
         (asm-buf-emit-u8! buf #xc0))

        ((string=? str "    bswapl %eax")
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xc8))

        ((string=? str "    bswapq %rax")
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xc8))

        ((string=? str "    bsfq %rcx, %rax")
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xbc)
         (asm-buf-emit-u8! buf #xc1))

        ((string=? str "    bsrq %rcx, %rax")
         (asm-buf-emit-u8! buf #x48)
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xbd)
         (asm-buf-emit-u8! buf #xc1))

        ((string=? str "    cpuid")
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #xa2))

        ((string=? str "    xgetbv")
         (asm-buf-emit-u8! buf #x0f)
         (asm-buf-emit-u8! buf #x01)
         (asm-buf-emit-u8! buf #xd0))

        ((parse-raw-rip-movq str) =>
         (lambda (m)
           (let* ((sym (car m))
                  (dst (cadr m)))
             (emit-rex! buf #t (reg-is-ext? dst) #f #f)
             (asm-buf-emit-u8! buf #x8b)
             (asm-buf-emit-u8! buf (modrm-byte 0 (reg-low3 dst) 5))
             (let ((off (asm-buf-pos buf)))
               (asm-buf-emit-u32! buf 0)
               (asm-context-add-reloc! ctx off sym 'R_X86_64_PC32 -4)))))

        ((parse-raw-rip-leaq str) =>
         (lambda (m)
           (let* ((sym (car m))
                  (dst (cadr m)))
             (emit-rex! buf #t (reg-is-ext? dst) #f #f)
             (asm-buf-emit-u8! buf #x8d)
             (asm-buf-emit-u8! buf (modrm-byte 0 (reg-low3 dst) 5))
             (let ((off (asm-buf-pos buf)))
               (asm-buf-emit-u32! buf 0)
               (asm-context-add-reloc! ctx off sym 'R_X86_64_PC32 -4)))))

        ;; Ignore assembler directives and comments (.globl, .type, .size, #)
        ((or (string-starts-with? str "    .globl")
             (string-starts-with? str "    .type")
             (string-starts-with? str "    .size")
             (string-starts-with? str "    #"))
         #f)

        (else
         (error "Unsupported raw snippet in x86-64-encode" str))))))

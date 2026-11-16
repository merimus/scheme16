;;; Native ELF64 Object Emitter Backend for Scheme16
;;; Emits complete ELF64 relocatable object (.o) files directly from lowered LIR and runtime metadata.

(define-library (codegen emit-elf)
  (export emit-elf64-from-codegen
          codegen->memory-module
          jit-build-module-from-codegen
          jit-execute-from-codegen)
  (import (scheme base)
          (scheme file)
          (scheme cxr)
          (scheme inexact)
          (scheme write)
          (scheme16 compat)
          (scheme16 constants)
          (codegen context)
          (codegen emit-tables)
          (codegen lir)
          (codegen x86-64-encode)
          (codegen elf64)
          (codegen dwarf-bin))
  (begin
    (define (void) #f)
    (define (logand a b) (%and a b))
    (define (logior . args)
      (let loop ((l args) (acc 0))
        (if (null? l) acc (loop (cdr l) (%or acc (car l))))))
    (define (ash val count) (%ashift val count))

    ;; Pure R7RS IEEE 754 double-precision float emitter using 32-bit fixnums
    (define (emit-flonum-ieee754! buf val)
      (cond
        ((nan? val)
         (asm-buf-emit-u32! buf 0)
         (asm-buf-emit-u32! buf #x7ff80000))
        ((infinite? val)
         (asm-buf-emit-u32! buf 0)
         (asm-buf-emit-u32! buf (if (> val 0.0) #x7ff00000 #xfff00000)))
        ((= val 0.0)
         (asm-buf-emit-u32! buf 0)
         (asm-buf-emit-u32! buf 0))
        (else
         (let* ((sign (if (< val 0.0) 1 0))
                (abs-val (abs val)))
           (let loop ((m abs-val) (e 0))
             (cond
               ((>= m 2.0) (loop (/ m 2.0) (+ e 1)))
               ((< m 1.0)  (loop (* m 2.0) (- e 1)))
               (else
                (let* ((biased-e (+ e 1023))
                       (frac (exact (round (* (- m 1.0) 4503599627370496.0))))
                       (lo32 (logand frac #xffffffff))
                       (hi32 (logior (ash sign 31)
                                     (ash (logand biased-e #x7ff) 20)
                                     (logand (ash frac -32) #xfffff))))
                  (asm-buf-emit-u32! buf lo32)
                  (asm-buf-emit-u32! buf hi32)))))))))

    ;; Helper to emit a 64-bit relocation slot into a section buffer
    (define (emit-reloc-quad! buf relocs-box target-sym-str)
      (let ((off (asm-buf-pos buf)))
        (asm-buf-emit-u64! buf 0)
        (set-car! relocs-box (cons (list off target-sym-str 'R_X86_64_64 0) (car relocs-box)))))

    ;; Builds in-memory assembled sections, symbols, and relocations
    (define (codegen->memory-module ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms)
      (let ((text-buf (make-asm-buf 16384))
            (text-ctx (make-asm-context))
            (rodata-buf (make-asm-buf 8192))
            (rodata-relocs-box (cons '() '()))
            (data-buf (make-asm-buf 8192))
            (data-relocs-box (cons '() '()))
            (defined-syms-box (cons '() '())))

        (define (register-sym! name-str sec-idx offset is-global? type . opt-size)
          (let ((sz (if (null? opt-size) 0 (car opt-size))))
            (set-car! defined-syms-box
                      (cons (list name-str sec-idx offset is-global? type sz)
                            (car defined-syms-box)))))

        ;; Pre-process allocation sites to intern their strings in ctx
        (let* ((mod-prefix (codegen-context-module-prefix-val ctx))
               (separate? (codegen-context-separate-mode? ctx))
               (c-wrappers (codegen-context-c-wrappers-val ctx))
               (local-globals (compute-local-globals ctx))
               (suffix (if mod-prefix (string-append "__" (symbol->string mod-prefix)) ""))
               (stackmaps-lbl (string-append "scheme_stackmaps" suffix))
               (closure-maps-lbl (string-append "scheme_closure_maps" suffix))
               (init-syms-lbl (string-append "scheme_init_symbols" suffix))
               (text-start-lbl (string-append ".Lscheme16_text_start" suffix))
               (text-end-lbl (string-append ".Lscheme16_text_end" suffix))
               (sym-names-lbl (string-append "symbol_names" suffix))
               (global-roots-lbl (string-append "scheme_global_roots" suffix))
               (alloc-sites-lbl (string-append "scheme_allocation_sites" suffix))
               (alloc-count-lbl (string-append "scheme_allocation_site_count" suffix))
               (dbg-count-lbl (string-append "scheme_debug_symbols_count" suffix))
               (dbg-table-lbl (string-append "scheme_debug_symbol_table" suffix))
               (entry-lbl (if mod-prefix
                              (string-append "scheme_module_init__" (symbol->string mod-prefix))
                              "scheme_entry"))
               (sites-assembly-data (prepare-allocation-sites-data ctx entry-lbl)))

          ;; ==================================================================
          ;; 1. Encode .text Section
          ;; ==================================================================
          (when (not mod-prefix)
            (encode-x86-64-insn! text-buf text-ctx (list 'label (string->symbol text-start-lbl))))
          (for-each
            (lambda (insn) (encode-x86-64-insn! text-buf text-ctx insn))
            (build-scheme-entry-assembly main-word-count main-assembly ctx))

          ;; Encode all compiled lambda procedures
          (for-each
            (lambda (insn) (encode-x86-64-insn! text-buf text-ctx insn))
            all-lambdas-assembly)

          ;; Encode scheme_init_symbols procedure
          (for-each
            (lambda (insn) (encode-x86-64-insn! text-buf text-ctx insn))
            (build-scheme-init-symbols-lir ctx init-syms-lbl text-end-lbl))

          ;; Resolve local branches in .text
          (resolve-local-branches! text-buf text-ctx)

          ;; Register all labels defined in .text into defined-syms-box
          (for-each
            (lambda (lbl-pair)
              (let* ((sym (car lbl-pair))
                     (off (cdr lbl-pair))
                     (sym-str (symbol->string sym))
                     (is-entry? (string=? sym-str entry-lbl))
                     (is-init?  (string=? sym-str init-syms-lbl))
                     (is-proc?  (memq sym debug-proc-labels))
                     (is-c-exp? (and (assoc sym-str c-wrappers) #t))
                     (is-raw-fn-exp? (and (>= (string-length sym-str) 5)
                                          (string=? (substring sym-str 0 5) "S16R_")))
                     (is-func?  (or is-entry? is-init? is-proc? is-c-exp? is-raw-fn-exp?))
                     (is-glob?  (or is-entry? is-c-exp? is-raw-fn-exp? (and (not separate?) is-proc?))))
                (register-sym! sym-str 1 off is-glob? (if is-func? 2 0))))
            (asm-context-labels text-ctx))

          ;; Also register human-readable procedure symbols from subprograms (e.g. inner-step, outer-step) as local symbols
          (let ((seen-names '()))
            (for-each
              (lambda (sub)
                (let* ((proc-name (list-ref sub 0))
                       (lbl (list-ref sub 3))
                       (end-lbl (list-ref sub 4))
                       (start-off (asm-context-lookup-label text-ctx lbl))
                       (end-off (asm-context-lookup-label text-ctx end-lbl)))
                  (if (and start-off
                           (not (string=? proc-name entry-lbl))
                           (not (string=? proc-name "scheme_entry"))
                           (not (string=? proc-name "lambda"))
                           (not (member proc-name seen-names)))
                      (begin
                        (set! seen-names (cons proc-name seen-names))
                        (register-sym! proc-name 1 start-off #f 2 (if end-off (- end-off start-off) 0)))
                      #f)))
              subprograms))

          ;; ==================================================================
          ;; 2. Encode .rodata and .data Sections
          ;; ==================================================================
          ;; 2a. scheme_stackmaps in .rodata
          (asm-buf-align! rodata-buf 8)
          (register-sym! stackmaps-lbl 2 (asm-buf-pos rodata-buf) (not mod-prefix) 1)
          (asm-buf-emit-u64! rodata-buf (length (codegen-context-stackmaps-val ctx)))
          (for-each
            (lambda (sm)
              (let ((lbl (car sm))
                    (local-count (cadr sm))
                    (frame-size-in-words (caddr sm))
                    (arg-count (cadddr sm)))
                (emit-reloc-quad! rodata-buf rodata-relocs-box (symbol->string lbl))
                (asm-buf-emit-u64! rodata-buf local-count)
                (asm-buf-emit-u64! rodata-buf frame-size-in-words)
                (asm-buf-emit-u64! rodata-buf arg-count)))
            (codegen-context-stackmaps-val ctx))

          ;; 2b. scheme_closure_maps in .data
          (let ((fv-strings-box (cons '() '()))
                (fv-arrays-box (cons '() '())))
            (asm-buf-align! data-buf 8)
            (register-sym! closure-maps-lbl 3 (asm-buf-pos data-buf) (not mod-prefix) 1)
            (asm-buf-emit-u64! data-buf (length (codegen-context-closure-metadata-val ctx)))
            (for-each
              (lambda (cm)
                (let* ((label (car cm))
                       (fvs (cadr cm))
                       (arr-lbl (gensym)))
                  (set-car! fv-arrays-box (cons (cons arr-lbl fvs) (car fv-arrays-box)))
                  (emit-reloc-quad! data-buf data-relocs-box (symbol->string label))
                  (emit-reloc-quad! data-buf data-relocs-box (symbol->string arr-lbl))
                  (asm-buf-emit-u64! data-buf (length fvs))))
              (codegen-context-closure-metadata-val ctx))

            (for-each
              (lambda (pair)
                (let ((arr-lbl (car pair))
                      (fvs (cdr pair)))
                  (asm-buf-align! data-buf 8)
                  (register-sym! (symbol->string arr-lbl) 3 (asm-buf-pos data-buf) #f 1)
                  (if (null? fvs)
                      (asm-buf-emit-u64! data-buf 0)
                      (for-each
                        (lambda (fv)
                          (let ((fv-lbl (gensym)))
                            (set-car! fv-strings-box (cons (cons fv-lbl (symbol->string fv)) (car fv-strings-box)))
                            (emit-reloc-quad! data-buf data-relocs-box (symbol->string fv-lbl))))
                        fvs))))
              (car fv-arrays-box))

            (for-each
              (lambda (pair)
                (let ((lbl (car pair))
                      (str (cdr pair)))
                  (register-sym! (symbol->string lbl) 2 (asm-buf-pos rodata-buf) #f 1)
                  (asm-buf-emit-asciz! rodata-buf str)))
              (car fv-strings-box)))

          ;; 2c. symbol_names in .rodata
          (asm-buf-align! rodata-buf 8)
          (register-sym! sym-names-lbl 2 (asm-buf-pos rodata-buf) (not mod-prefix) 1)
          (if (null? (codegen-context-symbols-val ctx))
              (asm-buf-emit-u64! rodata-buf 0)
              (let ((sym-labels (reverse (codegen-context-symbols-val ctx))))
                (for-each
                  (lambda (pair)
                    (emit-reloc-quad! rodata-buf rodata-relocs-box (symbol->string (cdr pair))))
                  sym-labels)
                (asm-buf-emit-u64! rodata-buf 0)
                (for-each
                  (lambda (pair)
                    (let ((sym (car pair))
                          (lbl (cdr pair)))
                      (register-sym! (symbol->string lbl) 2 (asm-buf-pos rodata-buf) #f 1)
                      (asm-buf-emit-asciz! rodata-buf (symbol->string sym))))
                  sym-labels)))

          ;; 2d. symbol slots and global slots in .data
          (for-each
            (lambda (pair)
              (let ((lbl (cdr pair)))
                (asm-buf-align! data-buf 8)
                (register-sym! (string-append (symbol->string lbl) "_slot") 3 (asm-buf-pos data-buf) #f 1)
                (asm-buf-emit-u64! data-buf 0)))
            (codegen-context-symbols-val ctx))

          (let ((mod-pstr-prefix (if mod-prefix (string-append (symbol->string mod-prefix) "_") #f)))
            (for-each
              (lambda (pair)
                (let* ((sym-str (symbol->string (car pair)))
                       (lbl (cdr pair))
                       (export-slot? (and mod-pstr-prefix
                                          (or (and (>= (string-length sym-str) (string-length mod-pstr-prefix))
                                                   (string=? (substring sym-str 0 (string-length mod-pstr-prefix))
                                                             mod-pstr-prefix))
                                              (and (string=? mod-pstr-prefix "lib_scheme_base_")
                                                   (not (and (>= (string-length sym-str) 4)
                                                             (string=? (substring sym-str 0 4) "g16_"))))))))
                  (asm-buf-align! data-buf 8)
                  (register-sym! (string-append (symbol->string lbl) "_slot") 3 (asm-buf-pos data-buf) export-slot? 1)
                  (asm-buf-emit-u64! data-buf val-void)))
              local-globals))

          ;; 2e. scheme_global_roots in .data
          (asm-buf-align! data-buf 8)
          (register-sym! global-roots-lbl 3 (asm-buf-pos data-buf) (not mod-prefix) 1)
          (asm-buf-emit-u64! data-buf (length local-globals))
          (for-each
            (lambda (pair)
              (let ((lbl (cdr pair)))
                (emit-reloc-quad! data-buf data-relocs-box (string-append (symbol->string lbl) "_slot"))))
            local-globals)

          ;; 2f. static closures in .data
          (for-each
            (lambda (entry)
              (let ((code-lbl (car entry))
                    (static-lbl (cadr entry))
                    (header-val (caddr entry)))
                (asm-buf-align! data-buf 8)
                (register-sym! (string-append (symbol->string static-lbl) "_header") 3 (asm-buf-pos data-buf) #f 1)
                (asm-buf-emit-u64! data-buf header-val)
                (register-sym! (symbol->string static-lbl) 3 (asm-buf-pos data-buf) #f 1)
                (emit-reloc-quad! data-buf data-relocs-box (symbol->string code-lbl))))
            (codegen-context-static-closures-val ctx))

          ;; 2g. string literals in .rodata
          (for-each
            (lambda (pair)
              (let* ((str (car pair))
                     (lbl (cadr pair))
                     (len (string-length str))
                     (header (make-heap-header len heap-type-string)))
                (asm-buf-align! rodata-buf 8)
                (asm-buf-emit-u64! rodata-buf header)
                (register-sym! (symbol->string lbl) 2 (asm-buf-pos rodata-buf) #f 1)
                (asm-buf-emit-asciz! rodata-buf str)))
            (codegen-context-strings-val ctx))

          ;; 2h. float literals in .rodata
          (for-each
            (lambda (pair)
              (let ((val (car pair))
                    (lbl (cdr pair)))
                (asm-buf-align! rodata-buf 8)
                (asm-buf-emit-u64! rodata-buf header-flonum)
                (register-sym! (symbol->string lbl) 2 (asm-buf-pos rodata-buf) #f 1)
                (emit-flonum-ieee754! rodata-buf val)))
            (codegen-context-flonums-val ctx))

          ;; 2i. scheme_allocation_sites in .rodata
          (asm-buf-align! rodata-buf 8)
          (register-sym! alloc-sites-lbl 2 (asm-buf-pos rodata-buf) (not mod-prefix) 1)
          (for-each
            (lambda (site-data)
              (let ((id (car site-data))
                    (proc-lbl (cadr site-data))
                    (type-lbl (caddr site-data)))
                (asm-buf-emit-u32! rodata-buf id)
                (asm-buf-emit-u32! rodata-buf 0)
                (emit-reloc-quad! rodata-buf rodata-relocs-box (symbol->string proc-lbl))
                (emit-reloc-quad! rodata-buf rodata-relocs-box (symbol->string type-lbl))))
            sites-assembly-data)
          (asm-buf-align! rodata-buf 4)
          (register-sym! alloc-count-lbl 2 (asm-buf-pos rodata-buf) (not mod-prefix) 1)
          (asm-buf-emit-u32! rodata-buf (length (codegen-context-allocation-sites-val ctx)))

          ;; 2j. scheme_debug_symbols_count and scheme_debug_symbol_table in .rodata
          (asm-buf-align! rodata-buf 8)
          (register-sym! dbg-count-lbl 2 (asm-buf-pos rodata-buf) (not mod-prefix) 1)
          (asm-buf-emit-u64! rodata-buf (+ 1 (length debug-proc-labels)))
          (register-sym! dbg-table-lbl 2 (asm-buf-pos rodata-buf) (not mod-prefix) 1)
          (let ((dbg-scheme-entry-lbl (symbol->string (gensym)))
                (dbg-entries (map (lambda (lbl)
                                    (list lbl (symbol->string (gensym)) (get-symbol-lineage lbl)))
                                  debug-proc-labels)))
            (emit-reloc-quad! rodata-buf rodata-relocs-box entry-lbl)
            (emit-reloc-quad! rodata-buf rodata-relocs-box dbg-scheme-entry-lbl)
            (for-each
              (lambda (e)
                (emit-reloc-quad! rodata-buf rodata-relocs-box (symbol->string (car e)))
                (emit-reloc-quad! rodata-buf rodata-relocs-box (cadr e)))
              dbg-entries)
            (register-sym! dbg-scheme-entry-lbl 2 (asm-buf-pos rodata-buf) #f 1)
            (asm-buf-emit-asciz! rodata-buf entry-lbl)
            (for-each
              (lambda (e)
                (register-sym! (cadr e) 2 (asm-buf-pos rodata-buf) #f 1)
                (asm-buf-emit-asciz! rodata-buf (caddr e)))
              dbg-entries))

          ;; 2k. If compiling a separate library module, emit scheme_module_done and scheme_module_desc
          (when mod-prefix
            (let* ((pstr (symbol->string mod-prefix))
                   (done-lbl (string-append "scheme_module_done__" pstr))
                   (desc-lbl (string-append "scheme_module_desc__" pstr))
                   (mod-name-lbl (string-append ".Lmod_name__" pstr)))
              (asm-buf-align! data-buf 8)
              (register-sym! done-lbl 3 (asm-buf-pos data-buf) #f 1)
              (asm-buf-emit-u64! data-buf 0)
              (register-sym! desc-lbl 3 (asm-buf-pos data-buf) #f 1)
              (emit-reloc-quad! data-buf data-relocs-box mod-name-lbl)
              (emit-reloc-quad! data-buf data-relocs-box stackmaps-lbl)
              (emit-reloc-quad! data-buf data-relocs-box closure-maps-lbl)
              (emit-reloc-quad! data-buf data-relocs-box global-roots-lbl)
              (emit-reloc-quad! data-buf data-relocs-box dbg-table-lbl)
              (asm-buf-emit-u64! data-buf (+ 1 (length debug-proc-labels)))
              (emit-reloc-quad! data-buf data-relocs-box text-start-lbl)
              (emit-reloc-quad! data-buf data-relocs-box text-end-lbl)
              (register-sym! mod-name-lbl 2 (asm-buf-pos rodata-buf) #f 1)
              (asm-buf-emit-asciz! rodata-buf pstr)))

          ;; 2l. Static buffers (.bss / .data / .rodata) and .incbin (.rodata)
          (let ((bss-pos 0)
                (bss-align 8)
                (rodata-align 8)
                (data-align 8))
            (for-each
              (lambda (buf-spec)
                (let* ((lbl (list-ref buf-spec 0))
                       (size (list-ref buf-spec 1))
                       (align (max 8 (list-ref buf-spec 2)))
                       (sec (list-ref buf-spec 3))
                       (globl? (list-ref buf-spec 4)))
                  (cond
                    ((eq? sec 'bss)
                     (when (> align bss-align) (set! bss-align align))
                     (let* ((rem (modulo bss-pos align))
                            (pad (if (= rem 0) 0 (- align rem)))
                            (off (+ bss-pos pad)))
                       (register-sym! lbl 'bss off globl? 1 size)
                       (set! bss-pos (+ off size))))
                    ((eq? sec 'data)
                     (when (> align data-align) (set! data-align align))
                     (asm-buf-align! data-buf align)
                     (register-sym! lbl 3 (asm-buf-pos data-buf) globl? 1 size)
                     (let loop ((i 0))
                       (when (< i size)
                         (asm-buf-emit-u8! data-buf 0)
                         (loop (+ i 1)))))
                    (else
                     (when (> align rodata-align) (set! rodata-align align))
                     (asm-buf-align! rodata-buf align)
                     (register-sym! lbl 2 (asm-buf-pos rodata-buf) globl? 1 size)
                     (let loop ((i 0))
                       (when (< i size)
                         (asm-buf-emit-u8! rodata-buf 0)
                         (loop (+ i 1))))))))
              (codegen-context-static-buffers-val ctx))
            (for-each
              (lambda (inc-spec)
                (let* ((s-lbl (list-ref inc-spec 0))
                       (e-lbl (list-ref inc-spec 1))
                       (path (list-ref inc-spec 2))
                       (align (max 8 (list-ref inc-spec 3))))
                  (when (> align rodata-align) (set! rodata-align align))
                  (asm-buf-align! rodata-buf align)
                  (let ((start-off (asm-buf-pos rodata-buf))
                        (p (open-binary-input-file path)))
                    (unless p
                      (error "define-static-incbin: cannot open binary file" path))
                    (let loop ((b (read-u8 p)))
                      (unless (eof-object? b)
                        (asm-buf-emit-u8! rodata-buf b)
                        (loop (read-u8 p))))
                    (close-input-port p)
                    (let ((end-off (asm-buf-pos rodata-buf)))
                      (register-sym! s-lbl 2 start-off #f 1 (- end-off start-off))
                      (register-sym! e-lbl 2 end-off #f 1 0)))))
              (codegen-context-static-incbins-val ctx))

            ;; Return in-memory assembled module components
            (let ((text-bv (asm-buf->bytevector text-buf))
                  (rodata-bv (asm-buf->bytevector rodata-buf))
                  (data-bv (asm-buf->bytevector data-buf))
                  (sec-ext (list bss-pos bss-align rodata-align data-align)))
              (list text-bv rodata-bv data-bv text-ctx
                    (reverse (car defined-syms-box))
                    (reverse (asm-context-relocs text-ctx))
                    (reverse (car rodata-relocs-box))
                    (reverse (car data-relocs-box))
                    sec-ext))))))

    ;; Master ELF64 Object Emitter
    (define (emit-elf64-from-codegen output-filename ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms opt-source-file)
      (let* ((mod (codegen->memory-module ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms))
             (text-bv (list-ref mod 0))
             (rodata-bv (list-ref mod 1))
             (data-bv (list-ref mod 2))
             (text-ctx (list-ref mod 3))
             (sym-specs (list-ref mod 4))
             (text-relocs (list-ref mod 5))
             (rodata-relocs (list-ref mod 6))
             (data-relocs (list-ref mod 7))
             (sec-ext (list-ref mod 8))
             (dwarf-sections (build-dwarf5-and-eh-frame-sections
                               ctx opt-source-file subprograms text-ctx (bytevector-length text-bv))))
        (write-elf64-object-file output-filename
                                 text-bv rodata-bv data-bv
                                 sym-specs
                                 text-relocs rodata-relocs data-relocs
                                 dwarf-sections
                                 sec-ext)))

    ;; In-memory JIT Module Builder (returns (list text-bv rodata-bv data-bv sym-specs all-relocs))
    (define (jit-build-module-from-codegen ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms)
      (let* ((mod (codegen->memory-module ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms))
             (text-bv (list-ref mod 0))
             (rodata-bv (list-ref mod 1))
             (orig-data-bv (list-ref mod 2))
             (orig-sym-specs (list-ref mod 4))
             (text-relocs (list-ref mod 5))
             (rodata-relocs (list-ref mod 6))
             (data-relocs (list-ref mod 7))
             (sec-ext (list-ref mod 8))
             (bss-size (list-ref sec-ext 0))
             (bss-align (list-ref sec-ext 1))
             (orig-data-len (bytevector-length orig-data-bv))
             (rem (modulo orig-data-len bss-align))
             (bss-base (if (= rem 0) orig-data-len (+ orig-data-len (- bss-align rem))))
             (data-bv (if (> bss-size 0)
                          (let ((buf (make-bytevector (+ bss-base bss-size) 0)))
                            (bytevector-copy! buf 0 orig-data-bv)
                            buf)
                          orig-data-bv))
             (sym-specs (if (> bss-size 0)
                            (map (lambda (s)
                                   (if (eq? (list-ref s 1) 'bss)
                                       (list (list-ref s 0) 3 (+ bss-base (list-ref s 2))
                                             (list-ref s 3) (list-ref s 4)
                                             (if (pair? (cdr (cddddr s))) (list-ref s 5) 0))
                                       s))
                                 orig-sym-specs)
                            orig-sym-specs))
             (tag-relocs (lambda (sec-idx relocs)
                           (map (lambda (r)
                                  (list sec-idx (car r) (cadr r) (reloc-type->code (caddr r)) (cadddr r)))
                                relocs)))
             (all-relocs (append (tag-relocs 1 text-relocs)
                                 (tag-relocs 2 rodata-relocs)
                                 (tag-relocs 3 data-relocs))))
        (list text-bv rodata-bv data-bv sym-specs all-relocs)))

    ;; In-memory JIT Execution Engine
    (define (jit-execute-from-codegen ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms)
      (let ((mod (jit-build-module-from-codegen ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms)))
        (%jit-execute-module (list-ref mod 0)
                             (list-ref mod 1)
                             (list-ref mod 2)
                             (list-ref mod 3)
                             (list-ref mod 4))))))



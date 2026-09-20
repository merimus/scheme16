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
               (defined-globals (codegen-context-defined-globals-val ctx))
               (imported-prefixes (codegen-context-imported-prefixes-val ctx))
               (external-imported-global?
                (lambda (sym)
                  (if (memq sym defined-globals)
                      #f
                      (let ((s (symbol->string sym)))
                        (or (let loop ((imps imported-prefixes))
                              (if (null? imps)
                                  #f
                                  (let* ((imp-str (symbol->string (car imps)))
                                         (p (string-append imp-str "_"))
                                         (plen (string-length p)))
                                    (if (and (>= (string-length s) plen)
                                             (string=? (substring s 0 plen) p))
                                        #t
                                        (loop (cdr imps))))))
                            (and (memq 'lib_scheme_base imported-prefixes)
                                 (memq sym '(+ - * = < > <= >= string-append append list->vector char->integer char? integer->char string-ref-int string-set-int! error collect-garbage file-exists? delete-file))))))))
               (local-globals (if separate?
                                  (let loop ((lst (codegen-context-globals-val ctx)) (acc '()))
                                    (if (null? lst)
                                        (reverse acc)
                                        (if (not (external-imported-global? (caar lst)))
                                            (loop (cdr lst) (cons (car lst) acc))
                                            (loop (cdr lst) acc))))
                                  (codegen-context-globals-val ctx)))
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
               (sites-assembly-data
                (map (lambda (site)
                       (let ((id (car site))
                             (proc-sym (if (and (pair? (cdr site)) (symbol? (cadr site))) (cadr site) (string->symbol entry-lbl)))
                             (type-sym (if (symbol? (cddr site)) (cddr site) 'unknown)))
                         (let ((proc-lbl (codegen-context-intern-string! ctx (symbol->string proc-sym)))
                               (type-lbl (codegen-context-intern-string! ctx (symbol->string type-sym))))
                           (list id proc-lbl type-lbl))))
                     (codegen-context-allocation-sites-val ctx))))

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
          (encode-x86-64-insn! text-buf text-ctx (list 'label (string->symbol init-syms-lbl)))
          (encode-x86-64-insn! text-buf text-ctx '(pushq %rbp))
          (encode-x86-64-insn! text-buf text-ctx '(movq %rsp %rbp))
          (for-each
            (lambda (pair)
              (let ((lbl (cdr pair)))
                (encode-x86-64-insn! text-buf text-ctx (list 'leaq (list 'offset lbl '%rip) '%rdi))
                (for-each
                  (lambda (insn) (encode-x86-64-insn! text-buf text-ctx insn))
                  (list '(movq %rsp %r11)
                        '(subq (imm 8) %rsp)
                        '(andq (imm -16) %rsp)
                        '(movq %r11 (offset 0 %rsp))
                        '(call "get_symbol")
                        '(movq (offset 0 %rsp) %rsp)))
                (encode-x86-64-insn! text-buf text-ctx
                  (list 'movq '%rax (list 'offset (string-append (symbol->string lbl) "_slot") '%rip)))))
            (codegen-context-symbols-val ctx))
          (encode-x86-64-insn! text-buf text-ctx '(movq %rbp %rsp))
          (encode-x86-64-insn! text-buf text-ctx '(popq %rbp))
          (encode-x86-64-insn! text-buf text-ctx '(ret))
          (encode-x86-64-insn! text-buf text-ctx (list 'label (string->symbol (string-append ".Lend_" init-syms-lbl))))
          (encode-x86-64-insn! text-buf text-ctx (list 'label (string->symbol text-end-lbl)))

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
                     (is-func?  (or is-entry? is-init? is-proc?)))
                (register-sym! sym-str 1 off (or is-entry? (and (not separate?) is-proc?)) (if is-func? 2 0))))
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

          ;; Return in-memory assembled module components
          (let ((text-bv (asm-buf->bytevector text-buf))
                (rodata-bv (asm-buf->bytevector rodata-buf))
                (data-bv (asm-buf->bytevector data-buf)))
            (list text-bv rodata-bv data-bv text-ctx
                  (reverse (car defined-syms-box))
                  (reverse (asm-context-relocs text-ctx))
                  (reverse (car rodata-relocs-box))
                  (reverse (car data-relocs-box)))))))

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
             (dwarf-sections (build-dwarf5-and-eh-frame-sections
                               ctx opt-source-file subprograms text-ctx (bytevector-length text-bv))))
        (write-elf64-object-file output-filename
                                 text-bv rodata-bv data-bv
                                 sym-specs
                                 text-relocs rodata-relocs data-relocs
                                 dwarf-sections)))

    ;; In-memory JIT Module Builder (returns (list text-bv rodata-bv data-bv sym-specs all-relocs))
    (define (jit-build-module-from-codegen ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms)
      (let* ((mod (codegen->memory-module ctx main-word-count main-assembly all-lambdas-assembly debug-proc-labels subprograms))
             (text-bv (list-ref mod 0))
             (rodata-bv (list-ref mod 1))
             (data-bv (list-ref mod 2))
             (sym-specs (list-ref mod 4))
             (text-relocs (list-ref mod 5))
             (rodata-relocs (list-ref mod 6))
             (data-relocs (list-ref mod 7))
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



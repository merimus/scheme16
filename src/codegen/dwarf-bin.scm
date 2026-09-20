;;; Binary DWARF 5 (.debug_abbrev, .debug_info, .debug_line) and .eh_frame Emitter for Scheme16
;;; Generates binary DWARF 5 debug and stack unwind sections directly for native ELF64 object files.

(define-library (codegen dwarf-bin)
  (export build-dwarf5-and-eh-frame-sections)
  (import (scheme base)
          (scheme cxr)
          (scheme write)
          (scheme16 compat)
          (codegen context)
          (codegen x86-64-encode))
  (begin
    (define (void) #f)
    (define (logand a b) (%and a b))
    (define (logior . args)
      (let loop ((l args) (acc 0))
        (if (null? l) acc (loop (cdr l) (%or acc (car l))))))
    (define (ash val count) (%ashift val count))

    ;; Helper to measure SLEB128 byte length
    (define (sleb128-length val)
      (let loop ((v val) (len 1))
        (let ((byte (logand v #x7f))
              (next (ash v -7)))
          (if (or (and (= next 0) (= (logand byte #x40) 0))
                  (and (= next -1) (not (= (logand byte #x40) 0))))
              len
              (loop next (+ len 1))))))

    ;; ========================================================================
    ;; 1. Build .eh_frame Section (CIE + per-function FDEs)
    ;; ========================================================================
    (define (build-eh-frame-section all-subprograms asm-ctx text-size)
      (let ((buf (make-asm-buf 512))
            (relocs '()))
        ;; 1. Common Information Entry (CIE) - 24 bytes
        (asm-buf-emit-u32! buf 20)   ;; length = 20 bytes
        (asm-buf-emit-u32! buf 0)    ;; CIE_id = 0
        (asm-buf-emit-u8! buf 1)     ;; version = 1
        (asm-buf-emit-asciz! buf "zR") ;; augmentation = "zR"
        (asm-buf-emit-uleb128! buf 1)  ;; code_alignment_factor = 1
        (asm-buf-emit-sleb128! buf -8) ;; data_alignment_factor = -8
        (asm-buf-emit-uleb128! buf 16) ;; return_address_register = %rip (16)
        (asm-buf-emit-uleb128! buf 1)  ;; augmentation_data_length = 1
        (asm-buf-emit-u8! buf #x1b)    ;; fde_pointer_encoding = DW_EH_PE_pcrel | DW_EH_PE_sdata4
        ;; Initial instructions: DW_CFA_def_cfa(%rsp=7, 8), DW_CFA_offset(%rip=16, 1)
        (asm-buf-emit-u8! buf #x0c) (asm-buf-emit-u8! buf 7) (asm-buf-emit-u8! buf 8)
        (asm-buf-emit-u8! buf #x90) (asm-buf-emit-u8! buf 1)
        (asm-buf-emit-u8! buf 0) (asm-buf-emit-u8! buf 0) ;; 2 bytes DW_CFA_nop padding

        ;; 2. Frame Description Entry (FDE) for each compiled procedure
        (for-each
          (lambda (sub)
            (let* ((lbl (list-ref sub 3))
                   (end-lbl (list-ref sub 4))
                   (start-off (or (asm-context-lookup-label asm-ctx lbl) 0))
                   (end-off (or (asm-context-lookup-label asm-ctx end-lbl) start-off))
                   (fn-size (max 1 (- end-off start-off)))
                   (fde-start (asm-buf-pos buf)))
              (asm-buf-emit-u32! buf 24) ;; FDE length = 24 bytes
              ;; CIE_pointer: offset from this field back to CIE start (0)
              (asm-buf-emit-u32! buf (+ fde-start 4))
              ;; initial_location: 32-bit PC-relative relocation to function start
              (let ((loc-pos (asm-buf-pos buf)))
                (asm-buf-emit-u32! buf 0)
                (set! relocs (cons (list loc-pos (symbol->string lbl) 'R_X86_64_PC32 0) relocs)))
              ;; address_range: function byte size
              (asm-buf-emit-u32! buf fn-size)
              ;; augmentation_data_length = 0
              (asm-buf-emit-uleb128! buf 0)
              ;; Prologue unwind opcodes (8 bytes + 3 bytes NOP padding = 11 bytes):
              ;; DW_CFA_advance_loc 1 (pushq %rbp)
              ;; DW_CFA_def_cfa_offset 16
              ;; DW_CFA_offset %rbp(6), 2 (at CFA - 16)
              ;; DW_CFA_advance_loc 3 (movq %rsp, %rbp)
              ;; DW_CFA_def_cfa_register %rbp(6)
              (asm-buf-emit-u8! buf #x41)
              (asm-buf-emit-u8! buf #x0e) (asm-buf-emit-u8! buf #x10)
              (asm-buf-emit-u8! buf #x86) (asm-buf-emit-u8! buf #x02)
              (asm-buf-emit-u8! buf #x43)
              (asm-buf-emit-u8! buf #x0d) (asm-buf-emit-u8! buf #x06)
              (asm-buf-emit-u8! buf 0) (asm-buf-emit-u8! buf 0)
              (asm-buf-emit-u8! buf 0)))
          all-subprograms)

        (cons (asm-buf->bytevector buf) (reverse relocs))))

    ;; ========================================================================
    ;; 2. Build .debug_abbrev Section
    ;; ========================================================================
    (define (build-debug-abbrev-section)
      (let ((buf (make-asm-buf 256)))
        ;; Abbrev 1: DW_TAG_compile_unit
        (asm-buf-emit-uleb128! buf 1)
        (asm-buf-emit-uleb128! buf #x11) ;; DW_TAG_compile_unit
        (asm-buf-emit-u8! buf 1)         ;; DW_CHILDREN_yes
        (asm-buf-emit-uleb128! buf #x25) (asm-buf-emit-uleb128! buf #x08) ;; DW_AT_producer DW_FORM_string
        (asm-buf-emit-uleb128! buf #x13) (asm-buf-emit-uleb128! buf #x05) ;; DW_AT_language DW_FORM_data2
        (asm-buf-emit-uleb128! buf #x03) (asm-buf-emit-uleb128! buf #x08) ;; DW_AT_name DW_FORM_string
        (asm-buf-emit-uleb128! buf #x11) (asm-buf-emit-uleb128! buf #x01) ;; DW_AT_low_pc DW_FORM_addr
        (asm-buf-emit-uleb128! buf #x12) (asm-buf-emit-uleb128! buf #x07) ;; DW_AT_high_pc DW_FORM_data8
        (asm-buf-emit-uleb128! buf #x10) (asm-buf-emit-uleb128! buf #x17) ;; DW_AT_stmt_list DW_FORM_sec_offset
        (asm-buf-emit-u8! buf 0) (asm-buf-emit-u8! buf 0)

        ;; Abbrev 2: DW_TAG_base_type
        (asm-buf-emit-uleb128! buf 2)
        (asm-buf-emit-uleb128! buf #x24) ;; DW_TAG_base_type
        (asm-buf-emit-u8! buf 0)         ;; DW_CHILDREN_no
        (asm-buf-emit-uleb128! buf #x03) (asm-buf-emit-uleb128! buf #x08) ;; DW_AT_name DW_FORM_string
        (asm-buf-emit-uleb128! buf #x0b) (asm-buf-emit-uleb128! buf #x0b) ;; DW_AT_byte_size DW_FORM_data1
        (asm-buf-emit-uleb128! buf #x3e) (asm-buf-emit-uleb128! buf #x0b) ;; DW_AT_encoding DW_FORM_data1
        (asm-buf-emit-u8! buf 0) (asm-buf-emit-u8! buf 0)

        ;; Abbrev 3: DW_TAG_subprogram (no children)
        (asm-buf-emit-uleb128! buf 3)
        (asm-buf-emit-uleb128! buf #x2e) ;; DW_TAG_subprogram
        (asm-buf-emit-u8! buf 0)         ;; DW_CHILDREN_no
        (asm-buf-emit-uleb128! buf #x03) (asm-buf-emit-uleb128! buf #x08) ;; DW_AT_name
        (asm-buf-emit-uleb128! buf #x3a) (asm-buf-emit-uleb128! buf #x0f) ;; DW_AT_decl_file
        (asm-buf-emit-uleb128! buf #x3b) (asm-buf-emit-uleb128! buf #x0f) ;; DW_AT_decl_line
        (asm-buf-emit-uleb128! buf #x11) (asm-buf-emit-uleb128! buf #x01) ;; DW_AT_low_pc
        (asm-buf-emit-uleb128! buf #x12) (asm-buf-emit-uleb128! buf #x07) ;; DW_AT_high_pc
        (asm-buf-emit-uleb128! buf #x40) (asm-buf-emit-uleb128! buf #x18) ;; DW_AT_frame_base
        (asm-buf-emit-u8! buf 0) (asm-buf-emit-u8! buf 0)

        ;; Abbrev 4: DW_TAG_subprogram (has children)
        (asm-buf-emit-uleb128! buf 4)
        (asm-buf-emit-uleb128! buf #x2e) ;; DW_TAG_subprogram
        (asm-buf-emit-u8! buf 1)         ;; DW_CHILDREN_yes
        (asm-buf-emit-uleb128! buf #x03) (asm-buf-emit-uleb128! buf #x08)
        (asm-buf-emit-uleb128! buf #x3a) (asm-buf-emit-uleb128! buf #x0f)
        (asm-buf-emit-uleb128! buf #x3b) (asm-buf-emit-uleb128! buf #x0f)
        (asm-buf-emit-uleb128! buf #x11) (asm-buf-emit-uleb128! buf #x01)
        (asm-buf-emit-uleb128! buf #x12) (asm-buf-emit-uleb128! buf #x07)
        (asm-buf-emit-uleb128! buf #x40) (asm-buf-emit-uleb128! buf #x18)
        (asm-buf-emit-u8! buf 0) (asm-buf-emit-u8! buf 0)

        ;; Abbrev 5: DW_TAG_formal_parameter
        (asm-buf-emit-uleb128! buf 5)
        (asm-buf-emit-uleb128! buf #x05) ;; DW_TAG_formal_parameter
        (asm-buf-emit-u8! buf 0)         ;; DW_CHILDREN_no
        (asm-buf-emit-uleb128! buf #x03) (asm-buf-emit-uleb128! buf #x08) ;; DW_AT_name
        (asm-buf-emit-uleb128! buf #x49) (asm-buf-emit-uleb128! buf #x13) ;; DW_AT_type DW_FORM_ref4
        (asm-buf-emit-uleb128! buf #x02) (asm-buf-emit-uleb128! buf #x18) ;; DW_AT_location DW_FORM_exprloc
        (asm-buf-emit-u8! buf 0) (asm-buf-emit-u8! buf 0)

        ;; End of abbreviations
        (asm-buf-emit-u8! buf 0)
        (asm-buf->bytevector buf)))

    ;; ========================================================================
    ;; 3. Build .debug_info Section
    ;; ========================================================================
    (define (build-debug-info-section primary-filename all-subprograms asm-ctx text-size entry-lbl)
      (let ((buf (make-asm-buf 4096))
            (relocs '()))
        ;; Length placeholder (u32 at offset 0)
        (asm-buf-emit-u32! buf 0)
        ;; DWARF version 5
        (asm-buf-emit-u16! buf 5)
        ;; Unit type: DW_UT_compile (0x01)
        (asm-buf-emit-u8! buf 1)
        ;; Address size: 8 bytes
        (asm-buf-emit-u8! buf 8)
        ;; debug_abbrev_offset (R_X86_64_32 to .debug_abbrev)
        (let ((abbrev-off-pos (asm-buf-pos buf)))
          (asm-buf-emit-u32! buf 0)
          (set! relocs (cons (list abbrev-off-pos ".debug_abbrev" 'R_X86_64_32 0) relocs)))

        ;; Root compile unit DIE (Abbrev 1)
        (asm-buf-emit-uleb128! buf 1)
        (asm-buf-emit-asciz! buf "Scheme16 1.0 (R7RS-Small Native Compiler)")
        (asm-buf-emit-u16! buf #x000c) ;; DW_LANG_Scheme
        (asm-buf-emit-asciz! buf primary-filename)
        ;; DW_AT_low_pc (R_X86_64_64 to entry-lbl)
        (let ((cu-low-pos (asm-buf-pos buf)))
          (asm-buf-emit-u64! buf 0)
          (set! relocs (cons (list cu-low-pos entry-lbl 'R_X86_64_64 0) relocs)))
        ;; DW_AT_high_pc (text-size)
        (asm-buf-emit-u64! buf text-size)
        ;; DW_AT_stmt_list (R_X86_64_32 to .debug_line)
        (let ((stmt-pos (asm-buf-pos buf)))
          (asm-buf-emit-u32! buf 0)
          (set! relocs (cons (list stmt-pos ".debug_line" 'R_X86_64_32 0) relocs)))

        ;; Base type scheme_val DIE (Abbrev 2)
        (let ((type-scheme-val-off (asm-buf-pos buf)))
          (asm-buf-emit-uleb128! buf 2)
          (asm-buf-emit-asciz! buf "scheme_val")
          (asm-buf-emit-u8! buf 8)
          (asm-buf-emit-u8! buf 7) ;; DW_ATE_unsigned

          ;; Emit each subprogram DIE
          (for-each
            (lambda (sub)
              (let* ((proc-name (list-ref sub 0))
                     (file-id (list-ref sub 1))
                     (line (list-ref sub 2))
                     (lbl (list-ref sub 3))
                     (end-lbl (list-ref sub 4))
                     (params (list-ref sub 5))
                     (start-off (or (asm-context-lookup-label asm-ctx lbl) 0))
                     (end-off (or (asm-context-lookup-label asm-ctx end-lbl) start-off))
                     (fn-size (max 1 (- end-off start-off))))
                (if (null? params)
                    ;; Abbrev 3: subprogram without children
                    (begin
                      (asm-buf-emit-uleb128! buf 3)
                      (asm-buf-emit-asciz! buf proc-name)
                      (asm-buf-emit-uleb128! buf file-id)
                      (asm-buf-emit-uleb128! buf line)
                      (let ((low-pos (asm-buf-pos buf)))
                        (asm-buf-emit-u64! buf 0)
                        (set! relocs (cons (list low-pos (symbol->string lbl) 'R_X86_64_64 0) relocs)))
                      (asm-buf-emit-u64! buf fn-size)
                      (asm-buf-emit-uleb128! buf 1)
                      (asm-buf-emit-u8! buf #x56)) ;; DW_OP_reg6 (%rbp)
                    ;; Abbrev 4: subprogram with children
                    (begin
                      (asm-buf-emit-uleb128! buf 4)
                      (asm-buf-emit-asciz! buf proc-name)
                      (asm-buf-emit-uleb128! buf file-id)
                      (asm-buf-emit-uleb128! buf line)
                      (let ((low-pos (asm-buf-pos buf)))
                        (asm-buf-emit-u64! buf 0)
                        (set! relocs (cons (list low-pos (symbol->string lbl) 'R_X86_64_64 0) relocs)))
                      (asm-buf-emit-u64! buf fn-size)
                      (asm-buf-emit-uleb128! buf 1)
                      (asm-buf-emit-u8! buf #x56) ;; DW_OP_reg6 (%rbp)
                      (let loop ((ps params) (idx 0))
                        (if (not (null? ps))
                            (let* ((p (car ps))
                                   (param-name (let ((lin (get-symbol-lineage p)))
                                                 (cond
                                                   ((symbol? lin) (symbol->string lin))
                                                   ((string? lin) lin)
                                                   ((symbol? p) (symbol->string p))
                                                   (else "arg"))))
                                   (offset (if (< idx 6)
                                               (- 0 (* (+ idx 2) 8))
                                               (+ 16 (* (- idx 6) 8))))
                                   (expr-len (+ 1 (sleb128-length offset))))
                              (asm-buf-emit-uleb128! buf 5) ;; DW_TAG_formal_parameter
                              (asm-buf-emit-asciz! buf param-name)
                              (asm-buf-emit-u32! buf type-scheme-val-off) ;; DW_AT_type
                              (asm-buf-emit-uleb128! buf expr-len)
                              (asm-buf-emit-u8! buf #x91) ;; DW_OP_fbreg
                              (asm-buf-emit-sleb128! buf offset)
                              (loop (cdr ps) (+ idx 1)))))
                      (asm-buf-emit-u8! buf 0))))) ;; End of subprogram children
            (reverse all-subprograms))

          ;; End of compile unit children
          (asm-buf-emit-u8! buf 0)
          ;; Patch unit_length
          (asm-buf-patch-s32! buf 0 (- (asm-buf-pos buf) 4))
          (cons (asm-buf->bytevector buf) (reverse relocs)))))

    ;; ========================================================================
    ;; 4. Build .debug_line Section (DWARF 5 Line Number Program)
    ;; ========================================================================
    (define (build-debug-line-section primary-filename files locs text-size entry-lbl)
      (let ((buf (make-asm-buf 512))
            (relocs '()))
        ;; Reserve 4 bytes for unit_length
        (asm-buf-emit-u32! buf 0)
        (asm-buf-emit-u16! buf 5) ;; DWARF 5
        (asm-buf-emit-u8! buf 8)  ;; address_size = 8
        (asm-buf-emit-u8! buf 0)  ;; segment_selector_size = 0
        ;; Reserve 4 bytes for header_length
        (let ((hdr-len-pos (asm-buf-pos buf)))
          (asm-buf-emit-u32! buf 0)
          (let ((hdr-start (asm-buf-pos buf)))
            (asm-buf-emit-u8! buf 1)   ;; minimum_instruction_length
            (asm-buf-emit-u8! buf 1)   ;; maximum_operations_per_instruction
            (asm-buf-emit-u8! buf 1)   ;; default_is_stmt
            (asm-buf-emit-u8! buf #xfb) ;; line_base = -5
            (asm-buf-emit-u8! buf 14)  ;; line_range = 14
            (asm-buf-emit-u8! buf 13)  ;; opcode_base = 13
            ;; standard_opcode_lengths for opcodes 1..12
            (for-each (lambda (b) (asm-buf-emit-u8! buf b))
                      '(0 1 1 1 1 0 0 0 1 0 0 1))
            ;; directory_entry_format_count = 1 (DW_LNCT_path = 1, DW_FORM_string = 8)
            (asm-buf-emit-u8! buf 1)
            (asm-buf-emit-uleb128! buf 1)
            (asm-buf-emit-uleb128! buf 8)
            ;; directories_count = 1 ("")
            (asm-buf-emit-uleb128! buf 1)
            (asm-buf-emit-asciz! buf "")
            ;; file_name_entry_format_count = 2 (DW_LNCT_path=1 DW_FORM_string=8, DW_LNCT_directory_index=2 DW_FORM_udata=15)
            (asm-buf-emit-u8! buf 2)
            (asm-buf-emit-uleb128! buf 1) (asm-buf-emit-uleb128! buf 8)
            (asm-buf-emit-uleb128! buf 2) (asm-buf-emit-uleb128! buf 15)

            ;; Build file table (index 0 is primary-filename, followed by files from ctx)
            (let* ((file-list (if (null? files)
                                  (list primary-filename)
                                  (map car (reverse files))))
                   (all-files (cons primary-filename file-list)))
              (asm-buf-emit-uleb128! buf (length all-files))
              (for-each
                (lambda (fname)
                  (let ((clean-fname (if (and (>= (string-length fname) 2)
                                              (string=? (substring fname 0 2) "./"))
                                         (substring fname 2 (string-length fname))
                                         fname)))
                    (asm-buf-emit-asciz! buf clean-fname)
                    (asm-buf-emit-uleb128! buf 0)))
                all-files))

            ;; Patch header_length
            (asm-buf-patch-s32! buf hdr-len-pos (- (asm-buf-pos buf) hdr-start))

            ;; Emit Line Number Program Bytecode:
            ;; 1. DW_LNE_set_address to entry-lbl (.text start)
            (asm-buf-emit-u8! buf 0) ;; extended opcode prefix
            (asm-buf-emit-uleb128! buf 9) ;; length = 1 + 8
            (asm-buf-emit-u8! buf 2) ;; DW_LNE_set_address
            (let ((addr-pos (asm-buf-pos buf)))
              (asm-buf-emit-u64! buf 0)
              (set! relocs (cons (list addr-pos entry-lbl 'R_X86_64_64 0) relocs)))

            ;; 2. Walk sorted/reversed locs: (offset file-id line col)
            (let ((ordered-locs (reverse locs)))
              (let loop ((ls ordered-locs) (cur-pc 0) (cur-file 1) (cur-line 1) (cur-col 0))
                (if (null? ls)
                    ;; End sequence at text-size
                    (let ((rem-pc (- text-size cur-pc)))
                      (if (> rem-pc 0)
                          (begin
                            (asm-buf-emit-u8! buf 2) ;; DW_LNS_advance_pc
                            (asm-buf-emit-uleb128! buf rem-pc))
                          #f)
                      (asm-buf-emit-u8! buf 0)
                      (asm-buf-emit-uleb128! buf 1)
                      (asm-buf-emit-u8! buf 1)) ;; DW_LNE_end_sequence
                    (let* ((entry (car ls))
                           (off (car entry))
                           (fid (cadr entry))
                           (ln (caddr entry))
                           (col (cadddr entry))
                           (delta-pc (- off cur-pc))
                           (delta-line (- ln cur-line)))
                      (if (not (= fid cur-file))
                          (begin
                            (asm-buf-emit-u8! buf 4) ;; DW_LNS_set_file
                            (asm-buf-emit-uleb128! buf fid))
                          #f)
                      (if (not (= col cur-col))
                          (begin
                            (asm-buf-emit-u8! buf 5) ;; DW_LNS_set_column
                            (asm-buf-emit-uleb128! buf col))
                          #f)
                      (if (> delta-pc 0)
                          (begin
                            (asm-buf-emit-u8! buf 2) ;; DW_LNS_advance_pc
                            (asm-buf-emit-uleb128! buf delta-pc))
                          #f)
                      (if (not (= delta-line 0))
                          (begin
                            (asm-buf-emit-u8! buf 3) ;; DW_LNS_advance_line
                            (asm-buf-emit-sleb128! buf delta-line))
                          #f)
                      (asm-buf-emit-u8! buf 1) ;; DW_LNS_copy
                      (loop (cdr ls) off fid ln col)))))

            ;; Patch unit_length
            (asm-buf-patch-s32! buf 0 (- (asm-buf-pos buf) 4))
            (cons (asm-buf->bytevector buf) (reverse relocs))))))

    ;; Master entry point: returns (list eh-frame-bv eh-frame-relocs debug-abbrev-bv debug-info-bv debug-info-relocs debug-line-bv debug-line-relocs)
    (define (build-dwarf5-and-eh-frame-sections ctx opt-source-file subprograms asm-ctx text-size)
      (let* ((files (codegen-context-files-val ctx))
             (mod-prefix (codegen-context-module-prefix-val ctx))
             (entry-lbl (if mod-prefix
                            (string-append "scheme_module_init__" (symbol->string mod-prefix))
                            "scheme_entry"))
             (entry-sym (string->symbol entry-lbl))
             (end-entry-sym (string->symbol (string-append ".Lend_" entry-lbl)))
             (primary-filename (cond
                                 ((and (string? opt-source-file) (not (string=? opt-source-file "")))
                                  opt-source-file)
                                 ((not (null? files))
                                  (caar (reverse files)))
                                 ((get-current-read-filename)
                                  (get-current-read-filename))
                                 (else "scheme_program.scm")))
             (primary-file-id (if (and (string? opt-source-file) (not (string=? opt-source-file "")))
                                  1
                                  (if (null? files) 1 (cdar (reverse files)))))
             (all-subprograms (cons (list entry-lbl primary-file-id 1 entry-sym end-entry-sym '() #f)
                                    subprograms))
             (eh-res (build-eh-frame-section all-subprograms asm-ctx text-size))
             (abbrev-bv (build-debug-abbrev-section))
             (info-res (build-debug-info-section primary-filename all-subprograms asm-ctx text-size entry-lbl))
             (line-res (build-debug-line-section primary-filename files (asm-context-locs asm-ctx) text-size entry-lbl)))
        (list (car eh-res) (cdr eh-res)
              abbrev-bv
              (car info-res) (cdr info-res)
              (car line-res) (cdr line-res))))))

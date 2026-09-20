;;; DWARF 5 Debug Information Sections (.debug_abbrev, .debug_info, .debug_line) emitter decomposed from codegen.scm
(define-library (codegen emit-dwarf)
  (export emit-dwarf5-sections)
  (import (scheme base)
          (scheme write)
          (scheme cxr)
          (scheme16 compat)
          (codegen context)
          (codegen emit-tables))
  (begin
    (define (emit-dwarf5-sections ctx opt-source-file subprograms port)
      (let* ((files (codegen-context-files-val ctx))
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
                                  (if (null? files)
                                      1
                                      (cdar (reverse files)))))
             (mod-prefix (codegen-context-module-prefix-val ctx))
             (entry-lbl (if mod-prefix
                            (string-append "scheme_module_init__" (symbol->string mod-prefix))
                            "scheme_entry"))
             (entry-sym (string->symbol entry-lbl))
             (end-entry-sym (string->symbol (string-append ".Lend_" entry-lbl)))
             (all-subprograms (cons (list entry-lbl primary-file-id 1 entry-sym end-entry-sym '() #f)
                                    subprograms)))

        (display ".section .debug_line,\"\",@progbits\n" port)
        (display ".Ldebug_line0:\n" port)
        (display ".section .debug_abbrev,\"\",@progbits\n" port)
        (display ".Labbrev_start:\n" port)
        ;; Abbrev 1: DW_TAG_compile_unit
        (display "    .uleb128 1\n" port)
        (display "    .uleb128 0x11\n" port) ; DW_TAG_compile_unit
        (display "    .byte 1\n" port)        ; DW_CHILDREN_yes
        (display "    .uleb128 0x25\n    .uleb128 0x08\n" port) ; DW_AT_producer DW_FORM_string
        (display "    .uleb128 0x13\n    .uleb128 0x05\n" port) ; DW_AT_language DW_FORM_data2
        (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
        (display "    .uleb128 0x11\n    .uleb128 0x01\n" port) ; DW_AT_low_pc DW_FORM_addr
        (display "    .uleb128 0x12\n    .uleb128 0x07\n" port) ; DW_AT_high_pc DW_FORM_data8
        (display "    .uleb128 0x10\n    .uleb128 0x17\n" port) ; DW_AT_stmt_list DW_FORM_sec_offset
        (display "    .byte 0, 0\n" port)

        ;; Abbrev 2: DW_TAG_base_type
        (display "    .uleb128 2\n" port)
        (display "    .uleb128 0x24\n" port) ; DW_TAG_base_type
        (display "    .byte 0\n" port)        ; DW_CHILDREN_no
        (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
        (display "    .uleb128 0x0b\n    .uleb128 0x0b\n" port) ; DW_AT_byte_size DW_FORM_data1
        (display "    .uleb128 0x3e\n    .uleb128 0x0b\n" port) ; DW_AT_encoding DW_FORM_data1
        (display "    .byte 0, 0\n" port)

        ;; Abbrev 3: DW_TAG_subprogram (no children)
        (display "    .uleb128 3\n" port)
        (display "    .uleb128 0x2e\n" port) ; DW_TAG_subprogram
        (display "    .byte 0\n" port)        ; DW_CHILDREN_no
        (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
        (display "    .uleb128 0x3a\n    .uleb128 0x0f\n" port) ; DW_AT_decl_file DW_FORM_udata
        (display "    .uleb128 0x3b\n    .uleb128 0x0f\n" port) ; DW_AT_decl_line DW_FORM_udata
        (display "    .uleb128 0x11\n    .uleb128 0x01\n" port) ; DW_AT_low_pc DW_FORM_addr
        (display "    .uleb128 0x12\n    .uleb128 0x07\n" port) ; DW_AT_high_pc DW_FORM_data8
        (display "    .uleb128 0x40\n    .uleb128 0x18\n" port) ; DW_AT_frame_base DW_FORM_exprloc
        (display "    .byte 0, 0\n" port)

        ;; Abbrev 4: DW_TAG_subprogram (has children)
        (display "    .uleb128 4\n" port)
        (display "    .uleb128 0x2e\n" port) ; DW_TAG_subprogram
        (display "    .byte 1\n" port)        ; DW_CHILDREN_yes
        (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
        (display "    .uleb128 0x3a\n    .uleb128 0x0f\n" port) ; DW_AT_decl_file DW_FORM_udata
        (display "    .uleb128 0x3b\n    .uleb128 0x0f\n" port) ; DW_AT_decl_line DW_FORM_udata
        (display "    .uleb128 0x11\n    .uleb128 0x01\n" port) ; DW_AT_low_pc DW_FORM_addr
        (display "    .uleb128 0x12\n    .uleb128 0x07\n" port) ; DW_AT_high_pc DW_FORM_data8
        (display "    .uleb128 0x40\n    .uleb128 0x18\n" port) ; DW_AT_frame_base DW_FORM_exprloc
        (display "    .byte 0, 0\n" port)

        ;; Abbrev 5: DW_TAG_formal_parameter
        (display "    .uleb128 5\n" port)
        (display "    .uleb128 0x05\n" port) ; DW_TAG_formal_parameter
        (display "    .byte 0\n" port)        ; DW_CHILDREN_no
        (display "    .uleb128 0x03\n    .uleb128 0x08\n" port) ; DW_AT_name DW_FORM_string
        (display "    .uleb128 0x49\n    .uleb128 0x13\n" port) ; DW_AT_type DW_FORM_ref4
        (display "    .uleb128 0x02\n    .uleb128 0x18\n" port) ; DW_AT_location DW_FORM_exprloc
        (display "    .byte 0, 0\n" port)

        (display "    .byte 0\n" port) ; End of abbreviations

        (display ".section .debug_info,\"\",@progbits\n" port)
        (display ".Lcu_begin:\n" port)
        (display "    .long .Lcu_end - .Lcu_start\n" port)
        (display ".Lcu_start:\n" port)
        (display "    .short 5\n" port)       ; DWARF version 5
        (display "    .byte 1\n" port)        ; DW_UT_compile
        (display "    .byte 8\n" port)        ; address_size = 8
        (display "    .long .Labbrev_start\n" port)

        ;; Root compile unit DIE
        (display "    .uleb128 1\n" port)
        (emit-asciz "Scheme16 1.0 (R7RS-Small Native Compiler)" port)
        (display "    .short 0x000c\n" port) ; DW_LANG_Scheme
        (emit-asciz primary-filename port)
        (let* ((mod-prefix (codegen-context-module-prefix-val ctx))
               (suffix (if mod-prefix (string-append "__" (symbol->string mod-prefix)) ""))
               (t-start (string-append ".Lscheme16_text_start" suffix))
               (t-end (string-append ".Lscheme16_text_end" suffix)))
          (display (string-append "    .quad " t-start "\n") port)
          (display (string-append "    .quad " t-end " - " t-start "\n") port))
        (display "    .long .Ldebug_line0\n" port)        ; DW_AT_stmt_list

        ;; Base type scheme_val
        (display ".Ltype_scheme_val:\n" port)
        (display "    .uleb128 2\n" port)
        (emit-asciz "scheme_val" port)
        (display "    .byte 8\n" port)
        (display "    .byte 7\n" port)        ; DW_ATE_unsigned

        ;; Emit each subprogram
        (for-each
          (lambda (sub)
            (let* ((proc-name (list-ref sub 0))
                   (file-id (list-ref sub 1))
                   (line (list-ref sub 2))
                   (lbl (list-ref sub 3))
                   (end-lbl (list-ref sub 4))
                   (params (list-ref sub 5))
                   (is-rest? (list-ref sub 6)))
              (if (null? params)
                  ;; Abbrev 3: subprogram without children
                  (begin
                    (display "    .uleb128 3\n" port)
                    (emit-asciz proc-name port)
                    (display "    .uleb128 " port) (display file-id port) (display "\n" port)
                    (display "    .uleb128 " port) (display line port) (display "\n" port)
                    (display "    .quad " port) (display lbl port) (display "\n" port)
                    (display "    .quad " port) (display end-lbl port) (display " - " port) (display lbl port) (display "\n" port)
                    (display "    .uleb128 1\n" port)
                    (display "    .byte 0x56\n" port)) ; DW_OP_reg6 (%rbp)
                  ;; Abbrev 4: subprogram with children
                  (begin
                    (display "    .uleb128 4\n" port)
                    (emit-asciz proc-name port)
                    (display "    .uleb128 " port) (display file-id port) (display "\n" port)
                    (display "    .uleb128 " port) (display line port) (display "\n" port)
                    (display "    .quad " port) (display lbl port) (display "\n" port)
                    (display "    .quad " port) (display end-lbl port) (display " - " port) (display lbl port) (display "\n" port)
                    (display "    .uleb128 1\n" port)
                    (display "    .byte 0x56\n" port) ; DW_OP_reg6 (%rbp)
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
                                 (start-loc (string-append ".Lstart_loc_" (symbol->string lbl) "_" (number->string idx)))
                                 (end-loc (string-append ".Lend_loc_" (symbol->string lbl) "_" (number->string idx))))
                            (display "    .uleb128 5\n" port) ; DW_TAG_formal_parameter
                            (emit-asciz param-name port)
                            (display "    .long .Ltype_scheme_val - .Lcu_begin\n" port)
                            (display "    .uleb128 " port) (display end-loc port) (display " - " port) (display start-loc port) (display "\n" port)
                            (display start-loc port) (display ":\n" port)
                            (display "    .byte 0x91\n" port) ; DW_OP_fbreg
                            (display "    .sleb128 " port) (display offset port) (display "\n" port)
                            (display end-loc port) (display ":\n" port)
                            (loop (cdr ps) (+ idx 1)))))
                    (display "    .byte 0\n" port))))) ; End of subprogram children
          (reverse all-subprograms))

        (display "    .byte 0\n" port) ; End of compile unit children
        (display ".Lcu_end:\n" port)))))

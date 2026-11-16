;;; Native ELF64 Relocatable Object (.o) Emitter for Scheme16
;;; Writes a standard x86-64 ELF64 relocatable object file directly from assembled bytevectors,
;;; including .text, .rodata, .data, .eh_frame, and DWARF 5 debug sections (.debug_abbrev, .debug_info, .debug_line).

(define-library (codegen elf64)
  (export write-elf64-object-file
          build-elf64-object-bytevector
          reloc-type->code)
  (import (scheme base)
          (scheme file)
          (scheme cxr)
          (scheme write)
          (srfi 69)
          (scheme16 compat)
          (codegen x86-64-encode))
  (begin
    (define (void) #f)
    (define (logand a b) (%and a b))
    (define (logior . args)
      (let loop ((l args) (acc 0))
        (if (null? l) acc (loop (cdr l) (%or acc (car l))))))
    (define (ash val count) (%ashift val count))

    ;; ELF Constants
    (define SHT_NULL     0)
    (define SHT_PROGBITS 1)
    (define SHT_SYMTAB   2)
    (define SHT_STRTAB   3)
    (define SHT_RELA     4)
    (define SHT_NOBITS   8)

    (define SHF_WRITE     #x01)
    (define SHF_ALLOC     #x02)
    (define SHF_EXECINSTR #x04)
    (define SHF_INFO_LINK #x40)

    (define STB_LOCAL  0)
    (define STB_GLOBAL 1)

    (define STT_NOTYPE  0)
    (define STT_OBJECT  1)
    (define STT_FUNC    2)
    (define STT_SECTION 3)
    (define STT_TLS     6)

    (define R_X86_64_64       1)
    (define R_X86_64_PC32     2)
    (define R_X86_64_PLT32    4)
    (define R_X86_64_GOTPCREL 9)
    (define R_X86_64_32       10)
    (define R_X86_64_GOTTPOFF 22)

    (define (reloc-type->code sym)
      (cond
        ((eq? sym 'R_X86_64_64)       R_X86_64_64)
        ((eq? sym 'R_X86_64_PC32)     R_X86_64_PC32)
        ((eq? sym 'R_X86_64_PLT32)    R_X86_64_PLT32)
        ((eq? sym 'R_X86_64_GOTPCREL) R_X86_64_GOTPCREL)
        ((eq? sym 'R_X86_64_32)       R_X86_64_32)
        ((eq? sym 'R_X86_64_GOTTPOFF) R_X86_64_GOTTPOFF)
        (else R_X86_64_PLT32)))

    ;; String table builder: interns strings and returns byte offset
    (define (make-strtab)
      (let ((buf (make-asm-buf 256)))
        (asm-buf-emit-u8! buf 0) ;; index 0 is empty string ""
        (cons buf (make-hash-table string=? string-hash))))

    (define (strtab-intern! st str)
      (let ((buf (car st))
            (ht (cdr st)))
        (let ((existing (hash-table-ref/default ht str #f)))
          (if existing
              existing
              (let ((off (asm-buf-pos buf))
                    (len (string-length str)))
                (let loop ((i 0))
                  (if (< i len)
                      (begin
                        (asm-buf-emit-u8! buf (string-ref-int str i))
                        (loop (+ i 1)))
                      (asm-buf-emit-u8! buf 0)))
                (hash-table-set! ht str off)
                off)))))

    (define (strtab->bytevector st)
      (asm-buf->bytevector (car st)))

    ;; Emits a 24-byte Elf64_Sym
    (define (emit-elf64-sym! buf name-off bind type shndx value size)
      (asm-buf-emit-u32! buf name-off)
      (asm-buf-emit-u8! buf (logior (ash bind 4) (logand type 15)))
      (asm-buf-emit-u8! buf 0) ;; st_other
      (asm-buf-emit-u16! buf shndx)
      (asm-buf-emit-u64! buf value)
      (asm-buf-emit-u64! buf size))

    ;; Emits a 24-byte Elf64_Rela
    (define (emit-elf64-rela! buf offset sym-idx reloc-type addend)
      (asm-buf-emit-u64! buf offset)
      (asm-buf-emit-u32! buf (logand reloc-type #xffffffff))
      (asm-buf-emit-u32! buf sym-idx)
      (asm-buf-emit-u64! buf addend))

    ;; Emits a 64-byte Elf64_Shdr
    (define (emit-elf64-shdr! buf name-off type flags addr offset size link info align entsize)
      (asm-buf-emit-u32! buf name-off)
      (asm-buf-emit-u32! buf type)
      (asm-buf-emit-u64! buf flags)
      (asm-buf-emit-u64! buf addr)
      (asm-buf-emit-u64! buf offset)
      (asm-buf-emit-u64! buf size)
      (asm-buf-emit-u32! buf link)
      (asm-buf-emit-u32! buf info)
      (asm-buf-emit-u64! buf align)
      (asm-buf-emit-u64! buf entsize))

    ;; Appends a bytevector to an asm-buf
    (define (asm-buf-emit-bv! out bv)
      (let ((len (bytevector-length bv)))
        (let loop ((i 0))
          (if (< i len)
              (begin
                (asm-buf-emit-u8! out (bytevector-u8-ref bv i))
                (loop (+ i 1)))
              #f))))

    ;; Builds a complete ELF64 relocatable object (.o) bytevector
    ;; Sections:
    ;;   0: NULL
    ;;   1: .text (SHT_PROGBITS, SHF_ALLOC | SHF_EXECINSTR)
    ;;   2: .rodata (SHT_PROGBITS, SHF_ALLOC)
    ;;   3: .data (SHT_PROGBITS, SHF_ALLOC | SHF_WRITE)
    ;;   [Optional DWARF 5 / CFI sections when dwarf-sections is provided]:
    ;;   4: .eh_frame (SHT_PROGBITS, SHF_ALLOC)
    ;;   5: .debug_abbrev (SHT_PROGBITS, 0)
    ;;   6: .debug_info (SHT_PROGBITS, 0)
    ;;   7: .debug_line (SHT_PROGBITS, 0)
    ;;   followed by .symtab, .strtab, .rela.*, and .shstrtab
    (define (build-elf64-object-bytevector text-bv rodata-bv data-bv
                                           defined-symbols
                                           text-relocs rodata-relocs data-relocs
                                           . opt-dwarf)
      (let* ((has-dwarf? (and (pair? opt-dwarf) (pair? (car opt-dwarf))))
             (dwarf-list (if has-dwarf? (car opt-dwarf) '()))
             (sec-ext (if (and (pair? opt-dwarf) (pair? (cdr opt-dwarf))) (cadr opt-dwarf) #f))
             (bss-size (if sec-ext (list-ref sec-ext 0) 0))
             (bss-align (if sec-ext (max 8 (list-ref sec-ext 1)) 8))
             (rodata-align (if sec-ext (max 8 (list-ref sec-ext 2)) 8))
             (data-align (if sec-ext (max 8 (list-ref sec-ext 3)) 8))
             (has-bss? (> bss-size 0))
             (bss-sec-idx (if has-dwarf? 16 9))
             (eh-frame-bv      (if has-dwarf? (list-ref dwarf-list 0) (make-bytevector 0 0)))
             (eh-frame-relocs  (if has-dwarf? (list-ref dwarf-list 1) '()))
             (debug-abbrev-bv  (if has-dwarf? (list-ref dwarf-list 2) (make-bytevector 0 0)))
             (debug-info-bv    (if has-dwarf? (list-ref dwarf-list 3) (make-bytevector 0 0)))
             (debug-info-relocs (if has-dwarf? (list-ref dwarf-list 4) '()))
             (debug-line-bv    (if has-dwarf? (list-ref dwarf-list 5) (make-bytevector 0 0)))
             (debug-line-relocs (if has-dwarf? (list-ref dwarf-list 6) '()))
             (shstrtab (make-strtab))
             (strtab (make-strtab))
             (symtab-buf (make-asm-buf 2048))
             (rela-text-buf (make-asm-buf 512))
             (rela-rodata-buf (make-asm-buf 512))
             (rela-data-buf (make-asm-buf 512))
             (rela-eh-frame-buf (make-asm-buf 256))
             (rela-debug-info-buf (make-asm-buf 512))
             (rela-debug-line-buf (make-asm-buf 256))
             (sym-index-map (make-hash-table string=? string-hash))
             (next-sym-idx 0))

        (define (add-sym! name-str bind type shndx value size)
          (let ((name-off (if (string=? name-str "") 0 (strtab-intern! strtab name-str)))
                (idx next-sym-idx))
            (emit-elf64-sym! symtab-buf name-off bind type shndx value size)
            (set! next-sym-idx (+ next-sym-idx 1))
            (if (not (string=? name-str ""))
                (hash-table-set! sym-index-map name-str idx)
                #f)
            idx))

        (define (lookup-or-add-sym! name-str sym-type)
          (let ((existing (hash-table-ref/default sym-index-map name-str #f)))
            (if existing
                existing
                (add-sym! name-str STB_GLOBAL sym-type 0 0 0))))

        ;; 1. Symbol 0: NULL symbol
        (add-sym! "" STB_LOCAL STT_NOTYPE 0 0 0)

        ;; 2. Local section symbols (1=.text, 2=.rodata, 3=.data, 4=.eh_frame, 5=.debug_abbrev, 6=.debug_info, 7=.debug_line)
        (add-sym! "" STB_LOCAL STT_SECTION 1 0 0)
        (add-sym! "" STB_LOCAL STT_SECTION 2 0 0)
        (add-sym! "" STB_LOCAL STT_SECTION 3 0 0)
        (if has-dwarf?
            (begin
              (add-sym! ".eh_frame" STB_LOCAL STT_SECTION 4 0 0)
              (add-sym! ".debug_abbrev" STB_LOCAL STT_SECTION 5 0 0)
              (add-sym! ".debug_info" STB_LOCAL STT_SECTION 6 0 0)
              (add-sym! ".debug_line" STB_LOCAL STT_SECTION 7 0 0))
            #f)

        ;; Separate defined symbols into local and global
        (let ((local-syms '())
              (global-syms '()))
          (for-each
            (lambda (s)
              (if (cadddr s)
                  (set! global-syms (cons s global-syms))
                  (set! local-syms (cons s local-syms))))
            defined-symbols)

          (for-each
            (lambda (s)
              (let ((sz (if (pair? (cdr (cddddr s))) (cadr (cddddr s)) 0))
                    (shndx (if (eq? (cadr s) 'bss) bss-sec-idx (cadr s))))
                (add-sym! (car s) STB_LOCAL (car (cddddr s)) shndx (caddr s) sz)))
            (reverse local-syms))

          (let ((first-global-sym-idx next-sym-idx))
            (for-each
              (lambda (s)
                (let ((sz (if (pair? (cdr (cddddr s))) (cadr (cddddr s)) 0))
                      (shndx (if (eq? (cadr s) 'bss) bss-sec-idx (cadr s))))
                  (add-sym! (car s) STB_GLOBAL (car (cddddr s)) shndx (caddr s) sz)))
              (reverse global-syms))

            ;; Emit relocations for .text, .rodata, .data, .eh_frame, .debug_info, .debug_line
            (let ((emit-relocs (lambda (relocs buf)
                                 (for-each
                                   (lambda (r)
                                     (let ((off (car r))
                                           (sym-name (cadr r))
                                           (rsym (caddr r))
                                           (rtype (reloc-type->code (caddr r)))
                                           (addend (cadddr r)))
                                       (let ((stype (if (eq? rsym 'R_X86_64_GOTTPOFF) STT_TLS STT_NOTYPE)))
                                         (emit-elf64-rela! buf off (lookup-or-add-sym! sym-name stype) rtype addend))))
                                   relocs))))
              (emit-relocs text-relocs rela-text-buf)
              (emit-relocs rodata-relocs rela-rodata-buf)
              (emit-relocs data-relocs rela-data-buf)
              (emit-relocs eh-frame-relocs rela-eh-frame-buf)
              (emit-relocs debug-info-relocs rela-debug-info-buf)
              (emit-relocs debug-line-relocs rela-debug-line-buf))

            ;; Section indices:
            ;; If has-dwarf?:
            ;;   1: .text
            ;;   2: .rodata
            ;;   3: .data
            ;;   4: .eh_frame
            ;;   5: .debug_abbrev
            ;;   6: .debug_info
            ;;   7: .debug_line
            ;;   8: .symtab
            ;;   9: .strtab
            ;;  10: .rela.text
            ;;  11: .rela.rodata
            ;;  12: .rela.data
            ;;  13: .rela.eh_frame
            ;;  14: .rela.debug_info
            ;;  15: .rela.debug_line
            ;;  16: .note.GNU-stack
            ;;  17: .shstrtab (total 18 sections)
            ;; If not has-dwarf?:
            ;;   1: .text, 2: .rodata, 3: .data, 4: .symtab, 5: .strtab,
            ;;   6: .rela.text, 7: .rela.rodata, 8: .rela.data, 9: .note.GNU-stack, 10: .shstrtab (11 sections)
            (let* ((symtab-sec-idx (if has-dwarf? 8 4))
                   (strtab-sec-idx (if has-dwarf? 9 5))
                   (shstrtab-sec-idx (if has-dwarf? (if has-bss? 18 17) (if has-bss? 11 10)))
                   (total-sections (if has-dwarf? (if has-bss? 19 18) (if has-bss? 12 11)))
                   (sh-name-text         (strtab-intern! shstrtab ".text"))
                   (sh-name-rodata       (strtab-intern! shstrtab ".rodata"))
                   (sh-name-data         (strtab-intern! shstrtab ".data"))
                   (sh-name-bss          (if has-bss? (strtab-intern! shstrtab ".bss") 0))
                   (sh-name-eh-frame     (if has-dwarf? (strtab-intern! shstrtab ".eh_frame") 0))
                   (sh-name-debug-abbrev (if has-dwarf? (strtab-intern! shstrtab ".debug_abbrev") 0))
                   (sh-name-debug-info   (if has-dwarf? (strtab-intern! shstrtab ".debug_info") 0))
                   (sh-name-debug-line   (if has-dwarf? (strtab-intern! shstrtab ".debug_line") 0))
                   (sh-name-symtab       (strtab-intern! shstrtab ".symtab"))
                   (sh-name-strtab       (strtab-intern! shstrtab ".strtab"))
                   (sh-name-rela-text    (strtab-intern! shstrtab ".rela.text"))
                   (sh-name-rela-ro      (strtab-intern! shstrtab ".rela.rodata"))
                   (sh-name-rela-data    (strtab-intern! shstrtab ".rela.data"))
                   (sh-name-rela-eh      (if has-dwarf? (strtab-intern! shstrtab ".rela.eh_frame") 0))
                   (sh-name-rela-dbginfo (if has-dwarf? (strtab-intern! shstrtab ".rela.debug_info") 0))
                   (sh-name-rela-dbgline (if has-dwarf? (strtab-intern! shstrtab ".rela.debug_line") 0))
                   (sh-name-gnustack     (strtab-intern! shstrtab ".note.GNU-stack"))
                   (sh-name-shstrtab     (strtab-intern! shstrtab ".shstrtab"))
                   (symtab-bv            (asm-buf->bytevector symtab-buf))
                   (strtab-bv            (strtab->bytevector strtab))
                   (shstrtab-bv          (strtab->bytevector shstrtab))
                   (rela-text-bv         (asm-buf->bytevector rela-text-buf))
                   (rela-rodata-bv       (asm-buf->bytevector rela-rodata-buf))
                   (rela-data-bv         (asm-buf->bytevector rela-data-buf))
                   (rela-eh-bv           (asm-buf->bytevector rela-eh-frame-buf))
                   (rela-dbginfo-bv      (asm-buf->bytevector rela-debug-info-buf))
                   (rela-dbgline-bv      (asm-buf->bytevector rela-debug-line-buf))
                   (out                  (make-asm-buf 16384)))

              ;; Reserve 64 bytes for ELF header
              (let loop ((i 0))
                (if (< i 64)
                    (begin (asm-buf-emit-u8! out 0) (loop (+ i 1)))
                    #f))

              ;; 1. .text
              (asm-buf-align! out 16)
              (let ((off-text (asm-buf-pos out)) (sz-text (bytevector-length text-bv)))
                (asm-buf-emit-bv! out text-bv)

                ;; 2. .rodata
                (asm-buf-align! out 8)
                (let ((off-rodata (asm-buf-pos out)) (sz-rodata (bytevector-length rodata-bv)))
                  (asm-buf-emit-bv! out rodata-bv)

                  ;; 3. .data
                  (asm-buf-align! out 8)
                  (let ((off-data (asm-buf-pos out)) (sz-data (bytevector-length data-bv)))
                    (asm-buf-emit-bv! out data-bv)

                    ;; 4..7: .eh_frame, .debug_abbrev, .debug_info, .debug_line
                    (asm-buf-align! out 8)
                    (let ((off-eh (asm-buf-pos out)) (sz-eh (bytevector-length eh-frame-bv)))
                      (if has-dwarf? (asm-buf-emit-bv! out eh-frame-bv) #f)

                      (let ((off-abbrev (asm-buf-pos out)) (sz-abbrev (bytevector-length debug-abbrev-bv)))
                        (if has-dwarf? (asm-buf-emit-bv! out debug-abbrev-bv) #f)

                        (let ((off-dbginfo (asm-buf-pos out)) (sz-dbginfo (bytevector-length debug-info-bv)))
                          (if has-dwarf? (asm-buf-emit-bv! out debug-info-bv) #f)

                          (let ((off-dbgline (asm-buf-pos out)) (sz-dbgline (bytevector-length debug-line-bv)))
                            (if has-dwarf? (asm-buf-emit-bv! out debug-line-bv) #f)

                            ;; .symtab
                            (asm-buf-align! out 8)
                            (let ((off-symtab (asm-buf-pos out)) (sz-symtab (bytevector-length symtab-bv)))
                              (asm-buf-emit-bv! out symtab-bv)

                              ;; .strtab
                              (let ((off-strtab (asm-buf-pos out)) (sz-strtab (bytevector-length strtab-bv)))
                                (asm-buf-emit-bv! out strtab-bv)

                                ;; .rela.text
                                (asm-buf-align! out 8)
                                (let ((off-rela-text (asm-buf-pos out)) (sz-rela-text (bytevector-length rela-text-bv)))
                                  (asm-buf-emit-bv! out rela-text-bv)

                                  ;; .rela.rodata
                                  (asm-buf-align! out 8)
                                  (let ((off-rela-ro (asm-buf-pos out)) (sz-rela-ro (bytevector-length rela-rodata-bv)))
                                    (asm-buf-emit-bv! out rela-rodata-bv)

                                    ;; .rela.data
                                    (asm-buf-align! out 8)
                                    (let ((off-rela-data (asm-buf-pos out)) (sz-rela-data (bytevector-length rela-data-bv)))
                                      (asm-buf-emit-bv! out rela-data-bv)

                                      ;; .rela.eh_frame, .rela.debug_info, .rela.debug_line
                                      (asm-buf-align! out 8)
                                      (let ((off-rela-eh (asm-buf-pos out)) (sz-rela-eh (bytevector-length rela-eh-bv)))
                                        (if has-dwarf? (asm-buf-emit-bv! out rela-eh-bv) #f)

                                        (asm-buf-align! out 8)
                                        (let ((off-rela-dbginfo (asm-buf-pos out)) (sz-rela-dbginfo (bytevector-length rela-dbginfo-bv)))
                                          (if has-dwarf? (asm-buf-emit-bv! out rela-dbginfo-bv) #f)

                                          (asm-buf-align! out 8)
                                          (let ((off-rela-dbgline (asm-buf-pos out)) (sz-rela-dbgline (bytevector-length rela-dbgline-bv)))
                                            (if has-dwarf? (asm-buf-emit-bv! out rela-dbgline-bv) #f)

                                            ;; .shstrtab
                                            (let ((off-shstrtab (asm-buf-pos out)) (sz-shstrtab (bytevector-length shstrtab-bv)))
                                              (asm-buf-emit-bv! out shstrtab-bv)

                                              ;; Section Header Table
                                              (asm-buf-align! out 8)
                                              (let ((shoff (asm-buf-pos out)))
                                                ;; 0: NULL
                                                (emit-elf64-shdr! out 0 SHT_NULL 0 0 0 0 0 0 0 0)
                                                ;; 1: .text
                                                (emit-elf64-shdr! out sh-name-text SHT_PROGBITS (logior SHF_ALLOC SHF_EXECINSTR) 0 off-text sz-text 0 0 16 0)
                                                ;; 2: .rodata
                                                (emit-elf64-shdr! out sh-name-rodata SHT_PROGBITS SHF_ALLOC 0 off-rodata sz-rodata 0 0 rodata-align 0)
                                                ;; 3: .data
                                                (emit-elf64-shdr! out sh-name-data SHT_PROGBITS (logior SHF_ALLOC SHF_WRITE) 0 off-data sz-data 0 0 data-align 0)

                                                (if has-dwarf?
                                                    (begin
                                                      ;; 4: .eh_frame
                                                      (emit-elf64-shdr! out sh-name-eh-frame SHT_PROGBITS SHF_ALLOC 0 off-eh sz-eh 0 0 8 0)
                                                      ;; 5: .debug_abbrev
                                                      (emit-elf64-shdr! out sh-name-debug-abbrev SHT_PROGBITS 0 0 off-abbrev sz-abbrev 0 0 1 0)
                                                      ;; 6: .debug_info
                                                      (emit-elf64-shdr! out sh-name-debug-info SHT_PROGBITS 0 0 off-dbginfo sz-dbginfo 0 0 1 0)
                                                      ;; 7: .debug_line
                                                      (emit-elf64-shdr! out sh-name-debug-line SHT_PROGBITS 0 0 off-dbgline sz-dbgline 0 0 1 0))
                                                    #f)

                                                ;; .symtab
                                                (emit-elf64-shdr! out sh-name-symtab SHT_SYMTAB 0 0 off-symtab sz-symtab strtab-sec-idx first-global-sym-idx 8 24)
                                                ;; .strtab
                                                (emit-elf64-shdr! out sh-name-strtab SHT_STRTAB 0 0 off-strtab sz-strtab 0 0 1 0)
                                                ;; .rela.text
                                                (emit-elf64-shdr! out sh-name-rela-text SHT_RELA SHF_INFO_LINK 0 off-rela-text sz-rela-text symtab-sec-idx 1 8 24)
                                                ;; .rela.rodata
                                                (emit-elf64-shdr! out sh-name-rela-ro SHT_RELA SHF_INFO_LINK 0 off-rela-ro sz-rela-ro symtab-sec-idx 2 8 24)
                                                ;; .rela.data
                                                (emit-elf64-shdr! out sh-name-rela-data SHT_RELA SHF_INFO_LINK 0 off-rela-data sz-rela-data symtab-sec-idx 3 8 24)

                                                (if has-dwarf?
                                                    (begin
                                                      ;; .rela.eh_frame (info = 4)
                                                      (emit-elf64-shdr! out sh-name-rela-eh SHT_RELA SHF_INFO_LINK 0 off-rela-eh sz-rela-eh symtab-sec-idx 4 8 24)
                                                      ;; .rela.debug_info (info = 6)
                                                      (emit-elf64-shdr! out sh-name-rela-dbginfo SHT_RELA SHF_INFO_LINK 0 off-rela-dbginfo sz-rela-dbginfo symtab-sec-idx 6 8 24)
                                                      ;; .rela.debug_line (info = 7)
                                                      (emit-elf64-shdr! out sh-name-rela-dbgline SHT_RELA SHF_INFO_LINK 0 off-rela-dbgline sz-rela-dbgline symtab-sec-idx 7 8 24))
                                                    #f)

                                                ;; .bss (when static buffers exist)
                                                (if has-bss?
                                                    (emit-elf64-shdr! out sh-name-bss SHT_NOBITS (logior SHF_ALLOC SHF_WRITE) 0 off-shstrtab bss-size 0 0 bss-align 0)
                                                    #f)
                                                ;; .note.GNU-stack
                                                (emit-elf64-shdr! out sh-name-gnustack SHT_PROGBITS 0 0 off-shstrtab 0 0 0 1 0)
                                                ;; .shstrtab
                                                (emit-elf64-shdr! out sh-name-shstrtab SHT_STRTAB 0 0 off-shstrtab sz-shstrtab 0 0 1 0)

                                                ;; Patch ELF64 Header (64 bytes at offset 0)
                                                (let ((hdr (make-asm-buf 64)))
                                                  (asm-buf-emit-u8! hdr #x7f)
                                                  (asm-buf-emit-u8! hdr #x45) ;; 'E'
                                                  (asm-buf-emit-u8! hdr #x4c) ;; 'L'
                                                  (asm-buf-emit-u8! hdr #x46) ;; 'F'
                                                  (asm-buf-emit-u8! hdr 2)    ;; ELFCLASS64
                                                  (asm-buf-emit-u8! hdr 1)    ;; ELFDATA2LSB
                                                  (asm-buf-emit-u8! hdr 1)    ;; EV_CURRENT
                                                  (asm-buf-emit-u8! hdr 0)    ;; ELFOSABI_NONE
                                                  (asm-buf-emit-u64! hdr 0)   ;; 8 bytes padding
                                                  (asm-buf-emit-u16! hdr 1)   ;; ET_REL
                                                  (asm-buf-emit-u16! hdr 62)  ;; EM_X86_64
                                                  (asm-buf-emit-u32! hdr 1)
                                                  (asm-buf-emit-u64! hdr 0)
                                                  (asm-buf-emit-u64! hdr 0)
                                                  (asm-buf-emit-u64! hdr shoff)
                                                  (asm-buf-emit-u32! hdr 0)
                                                  (asm-buf-emit-u16! hdr 64)
                                                  (asm-buf-emit-u16! hdr 0)
                                                  (asm-buf-emit-u16! hdr 0)
                                                  (asm-buf-emit-u16! hdr 64)
                                                  (asm-buf-emit-u16! hdr total-sections)
                                                  (asm-buf-emit-u16! hdr shstrtab-sec-idx)

                                                  (let ((hdr-bv (asm-buf->bytevector hdr))
                                                        (final-bv (asm-buf->bytevector out)))
                                                    (bytevector-copy! final-bv 0 hdr-bv 0 64)
                                                    final-bv))))))))))))))))))))))))

    (define (write-elf64-object-file filename text-bv rodata-bv data-bv
                                     defined-symbols
                                     text-relocs rodata-relocs data-relocs . opt-dwarf-sections)
      (let ((bv (apply build-elf64-object-bytevector
                       text-bv rodata-bv data-bv
                       defined-symbols
                       text-relocs rodata-relocs data-relocs
                       opt-dwarf-sections))
            (p (open-binary-output-file filename)))
        (write-bytevector bv p)
        (close-output-port p)))))

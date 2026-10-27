(define-library (scheme16 gc stackmap)
  (export
    gc-init-stackmaps!
    stackmap-lookup
    stackmap-entry-label
    stackmap-entry-local-count
    stackmap-entry-frame-size
    stackmap-entry-arg-count
    is-heap-ptr?
    k-get-scheme-stackmaps
    k-get-current-thread
    k-get-active-threads
    k-get-scheme-entry-frame-size
    k-get-scheme-global-roots
    k-get-caller-frame
    gc-trace-stack-chain!
    gc-trace-thread-stack!
    gc-trace-thread-roots!
    gc-trace-global-roots!)
  (import (scheme base)
          (scheme16 foreign)
          (scheme16 primitives)
          (scheme16 thread-offsets)
          (scheme16 gc mmap))
  (begin
    ;; 1. C runtime bridge leaf FFI
    (define-foreign-leaf k-get-scheme-stackmaps () raw-ptr "k_get_scheme_stackmaps")
    (define-foreign-leaf k-get-current-thread () raw-ptr "k_get_current_thread")
    (define-foreign-leaf k-get-active-threads (raw-ptr int) int "k_get_active_threads")
    (define-foreign-leaf k-get-scheme-entry-frame-size () int64 "k_get_scheme_entry_frame_size")
    (define-foreign-leaf k-get-scheme-global-roots () raw-ptr "k_get_scheme_global_roots")
    (define-foreign-leaf k-get-caller-frame () raw-ptr "k_get_caller_frame")

    ;; 2. Stackmap Index State
    ;; Sorted index table: array of 16-byte pairs (ret-addr, entry-ptr)
    (define *sm-index-base* (ptr-null))
    (define *sm-index-count* 0)

    ;; Direct-mapped cache: 64 slots, 16 bytes each (ret-addr, entry-ptr)
    (define *sm-cache-base* (ptr-null))

    ;; Stackmap entry accessors
    (define (stackmap-entry-label sm)
      (ptr-read-u64 sm 0))

    (define (stackmap-entry-local-count sm)
      (ptr->fixnum (ptr-read-u64 sm 8)))

    (define (stackmap-entry-frame-size sm)
      (ptr->fixnum (ptr-read-u64 sm 16)))

    (define (stackmap-entry-arg-count sm)
      (ptr->fixnum (ptr-read-u64 sm 24)))

    ;; Heap pointer check: heap object pointers have bit 0 set ((val & 7) == 1)
    (define (is-heap-ptr? val)
      (u64=? (u64-and val 7) 1))

    ;; In-place quicksort of 16-byte pairs (ret-addr, entry-ptr)
    (define (index-swap! base i j)
      (let* ((off-i (* i 16))
             (off-j (* j 16))
             (k1 (ptr-read-u64 base off-i))
             (v1 (ptr-read-u64 base (+ off-i 8)))
             (k2 (ptr-read-u64 base off-j))
             (v2 (ptr-read-u64 base (+ off-j 8))))
        (ptr-write-u64! base off-i k2)
        (ptr-write-u64! base (+ off-i 8) v2)
        (ptr-write-u64! base off-j k1)
        (ptr-write-u64! base (+ off-j 8) v1)))

    (define (partition! base lo hi pivot-val)
      (let loop ((i (- lo 1))
                 (j (+ hi 1)))
        (let* ((new-i (let advance-i ((idx (+ i 1)))
                        (if (u64<? (ptr-read-u64 base (* idx 16)) pivot-val)
                            (advance-i (+ idx 1))
                            idx)))
               (new-j (let advance-j ((jdx (- j 1)))
                        (if (u64>? (ptr-read-u64 base (* jdx 16)) pivot-val)
                            (advance-j (- jdx 1))
                            jdx))))
          (if (>= new-i new-j)
              new-j
              (begin
                (index-swap! base new-i new-j)
                (loop new-i new-j))))))

    (define (quicksort-index! base lo hi)
      (if (< lo hi)
          (let* ((pivot-idx (+ lo (quotient (- hi lo) 2)))
                 (pivot-val (ptr-read-u64 base (* pivot-idx 16)))
                 (p (partition! base lo hi pivot-val)))
            (quicksort-index! base lo p)
            (quicksort-index! base (+ p 1) hi))))

    ;; Initialize stackmaps index
    (define (gc-init-stackmaps!)
      (let ((sm-base (k-get-scheme-stackmaps)))
        (if (not (ptr-null? sm-base))
            (let ((count (ptr->fixnum (ptr-read-u64 sm-base 0))))
              (set! *sm-index-count* count)
              (if (> count 0)
                  (let* ((bytes (* count 16))
                         (pages (quotient (+ bytes 4095) 4096))
                         (idx-mem (gc-alloc-pages pages)))
                    (set! *sm-index-base* idx-mem)
                    ;; Populate index entries
                    (let loop ((i 0))
                      (if (< i count)
                          (let* ((entry-ptr (ptr+ sm-base (+ 8 (* i 32))))
                                 (ret-addr (ptr-read-u64 entry-ptr 0))
                                 (slot (ptr+ idx-mem (* i 16))))
                            (ptr-write-u64! slot 0 ret-addr)
                            (ptr-write-u64! slot 8 entry-ptr)
                            (loop (+ i 1)))))
                    ;; Sort index entries
                    (quicksort-index! idx-mem 0 (- count 1))))
              ;; Allocate 1 page for 64-entry cache
              (let ((cache-mem (gc-alloc-pages 1)))
                (set! *sm-cache-base* cache-mem)
                ;; Zero cache
                (let clp ((i 0))
                  (if (< i 64)
                      (let ((slot (ptr+ cache-mem (* i 16))))
                        (ptr-write-u64! slot 0 0)
                        (ptr-write-u64! slot 8 0)
                        (clp (+ i 1))))))))))

    ;; Binary search on sorted index table
    (define (stackmap-lookup ret-addr)
      (if (or (ptr-null? *sm-index-base*) (= *sm-index-count* 0))
          (ptr-null)
          ;; 1. Check direct cache
          (let* ((hash (if (not (ptr-null? *sm-cache-base*))
                           (ptr->fixnum (u64-and (u64-shift-right ret-addr 3) 63))
                           -1))
                 (c-slot (if (>= hash 0) (ptr+ *sm-cache-base* (* hash 16)) (ptr-null)))
                 (c-addr (if (not (ptr-null? c-slot)) (ptr-read-u64 c-slot 0) 0)))
            (if (and (not (ptr-null? c-slot)) (u64=? c-addr ret-addr))
                (ptr-read-u64 c-slot 8)
                ;; 2. Binary search
                (let bsearch ((lo 0) (hi (- *sm-index-count* 1)))
                  (if (> lo hi)
                      (ptr-null)
                      (let* ((mid (+ lo (quotient (- hi lo) 2)))
                             (slot (ptr+ *sm-index-base* (* mid 16)))
                             (mid-addr (ptr-read-u64 slot 0)))
                        (cond
                          ((u64=? mid-addr ret-addr)
                           (let ((entry-ptr (ptr-read-u64 slot 8)))
                             (if (not (ptr-null? c-slot))
                                 (begin
                                   (ptr-write-u64! c-slot 0 ret-addr)
                                   (ptr-write-u64! c-slot 8 entry-ptr)))
                             entry-ptr))
                          ((u64<? ret-addr mid-addr)
                           (bsearch lo (- mid 1)))
                          (else
                           (bsearch (+ mid 1) hi))))))))))

    (define (ffi-saved-rbp-match? thread-ptr rbp ffi-depth)
      (let loop ((d 0))
        (if (< d ffi-depth)
            (let* ((saved (ptr-read-u64 (ptr+ thread-ptr (+ thread-offset-ffi-saved-rbp (* d 8))) 0))
                   (entry-bottom (ptr-read-u64 (ptr+ thread-ptr (+ thread-offset-ffi-entry-bottom-rbp (* d 8))) 0)))
              (if (or (u64=? rbp saved) (u64=? rbp entry-bottom))
                  #t
                  (loop (+ d 1))))
            #f)))

    (define (gc-trace-stack-chain! thread-ptr callee-frame-rbp ret-addr root-visitor-fn)
      (if (not (ptr-null? callee-frame-rbp))
          (let ((stack-bottom (ptr-read-u64 (ptr+ thread-ptr thread-offset-stack-bottom)))
                (entry-frame-size (ptr->fixnum (ptr-read-u64 (ptr+ thread-ptr thread-offset-entry-frame-size))))
                (ffi-depth (ptr-read-u32 (ptr+ thread-ptr thread-offset-ffi-depth))))
            (let loop ((curr callee-frame-rbp)
                       (curr-ret ret-addr))
              (if (not (ptr-null? curr))
                  (cond
                    ((not (u64=? (u64-and curr 7) 0)) #f)
                    ((u64<? curr 4096) #f)
                    ((u64=? curr stack-bottom) #f)
                    (else
                     (let* ((saved-rbp (ptr-read-u64 curr 0))
                            (sm (stackmap-lookup curr-ret)))
                       (if (not (ptr-null? sm))
                           (let ((local-count (stackmap-entry-local-count sm))
                                 (frame-size (stackmap-entry-frame-size sm))
                                 (arg-count (stackmap-entry-arg-count sm)))
                             ;; Scan local slots
                             (let scan-locals ((j 0))
                               (if (< j local-count)
                                   (let* ((slot-addr (ptr- curr (* (+ 1 j) 8)))
                                          (val (ptr-read-u64 slot-addr 0)))
                                     (if (is-heap-ptr? val)
                                         (root-visitor-fn slot-addr))
                                     (scan-locals (+ j 1)))))
                             ;; Scan arg slots
                             (let scan-args ((j 0))
                               (if (< j arg-count)
                                   (let* ((slot-addr (ptr- curr (* (+ frame-size 1 j) 8)))
                                          (val (ptr-read-u64 slot-addr 0)))
                                     (if (is-heap-ptr? val)
                                         (root-visitor-fn slot-addr))
                                     (scan-args (+ j 1))))))
                           ;; Fallback for entry frame
                           (if (and (not (ptr-null? saved-rbp))
                                    (u64=? (u64-and saved-rbp 7) 0)
                                    (u64>=? saved-rbp 4096)
                                    (u64=? (ptr-read-u64 saved-rbp 0) stack-bottom))
                               (let ((eff-size (if (> entry-frame-size 0)
                                                   entry-frame-size
                                                   (k-get-scheme-entry-frame-size))))
                                 (let scan-entry ((i 1))
                                   (if (< i eff-size)
                                       (let* ((slot-addr (ptr- curr (* i 8)))
                                              (val (ptr-read-u64 slot-addr 0)))
                                         (if (is-heap-ptr? val)
                                             (root-visitor-fn slot-addr))
                                         (scan-entry (+ i 1))))))))
                       (cond
                         ((or (ptr-null? saved-rbp) (u64=? saved-rbp stack-bottom))
                          #f)
                         ((ffi-saved-rbp-match? thread-ptr saved-rbp ffi-depth)
                          #f)
                         ((or (not (u64=? (u64-and saved-rbp 7) 0)) (u64<? saved-rbp 4096))
                          #f)
                         (else
                          (let ((next-ret (ptr-read-u64 curr 8)))
                            (loop saved-rbp next-ret))))))))))))

    (define (gc-trace-thread-stack! thread-ptr root-visitor-fn)
      (let ((stack-bottom (ptr-read-u64 (ptr+ thread-ptr thread-offset-stack-bottom))))
        (if (not (ptr-null? stack-bottom))
            (begin
              ;; 1. Check blocking C call
              (let ((blocking-ret (ptr-read-u64 (ptr+ thread-ptr thread-offset-blocking-c-call-return-address)))
                    (last-rbp (ptr-read-u64 (ptr+ thread-ptr thread-offset-last-scheme-rbp))))
                (if (not (ptr-null? blocking-ret))
                    (gc-trace-stack-chain! thread-ptr last-rbp blocking-ret root-visitor-fn)
                    (if (not (ptr-null? last-rbp))
                        (let ((ret (ptr-read-u64 last-rbp 8))
                              (caller-rbp (ptr-read-u64 last-rbp 0)))
                          (gc-trace-stack-chain! thread-ptr caller-rbp ret root-visitor-fn)))))
              ;; 2. FFI saved frames
              (let ((ffi-depth (ptr-read-u32 (ptr+ thread-ptr thread-offset-ffi-depth))))
                (let ffi-loop ((d 0))
                  (if (< d ffi-depth)
                      (let ((saved-rbp (ptr-read-u64 (ptr+ thread-ptr (+ thread-offset-ffi-saved-rbp (* d 8)))))
                            (saved-ret (ptr-read-u64 (ptr+ thread-ptr (+ thread-offset-ffi-saved-ret-addr (* d 8))))))
                        (if (and (not (ptr-null? saved-rbp)) (not (ptr-null? saved-ret)))
                            (gc-trace-stack-chain! thread-ptr saved-rbp saved-ret root-visitor-fn))
                        (ffi-loop (+ d 1))))))))))

    (define (gc-trace-thread-roots! thread-ptr root-visitor-fn)
      ;; Exception handler
      (let ((slot (ptr+ thread-ptr thread-offset-exception-handler)))
        (if (is-heap-ptr? (ptr-read-u64 slot))
            (root-visitor-fn slot)))
      ;; Active wind handlers
      (let ((slot (ptr+ thread-ptr thread-offset-active-wind-handlers)))
        (if (is-heap-ptr? (ptr-read-u64 slot))
            (root-visitor-fn slot)))
      ;; Thunk
      (let ((slot (ptr+ thread-ptr thread-offset-thunk)))
        (if (is-heap-ptr? (ptr-read-u64 slot))
            (root-visitor-fn slot)))
      ;; Result
      (let ((slot (ptr+ thread-ptr thread-offset-result)))
        (if (is-heap-ptr? (ptr-read-u64 slot))
            (root-visitor-fn slot)))
      ;; Extra root stack depth & levels
      (let ((depth (ptr-read-u32 (ptr+ thread-ptr thread-offset-extra-root-stack-depth))))
        (let d-loop ((d 0))
          (if (< d depth)
              (let* ((ptrs-base (ptr+ thread-ptr thread-offset-extra-root-stack-ptrs))
                     (counts-base (ptr+ thread-ptr thread-offset-extra-root-stack-counts))
                     (lvl-roots (ptr-read-u64 (ptr+ ptrs-base (* d 8))))
                     (lvl-count (ptr-read-u32 (ptr+ counts-base (* d 4)))))
                (if (not (ptr-null? lvl-roots))
                    (let c-loop ((i 0))
                      (if (< i lvl-count)
                          (let ((slot (ptr+ lvl-roots (* i 8))))
                            (if (is-heap-ptr? (ptr-read-u64 slot))
                                (root-visitor-fn slot))
                            (c-loop (+ i 1))))))
                (d-loop (+ d 1)))))))

    (define (gc-trace-global-roots! root-visitor-fn)
      (let ((roots-base (k-get-scheme-global-roots)))
        (if (not (ptr-null? roots-base))
            (let ((count (ptr->fixnum (ptr-read-u64 roots-base 0))))
              (let loop ((i 1))
                (if (<= i count)
                    (let ((slot (ptr-read-u64 (ptr+ roots-base (* i 8)))))
                      (if (and (not (ptr-null? slot))
                               (is-heap-ptr? (ptr-read-u64 slot)))
                          (root-visitor-fn slot))
                      (loop (+ i 1)))))))))))

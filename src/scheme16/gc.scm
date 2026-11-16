(define-library (scheme16 gc)
  (export
    gc-init!
    gc-minor!
    gc-major!
    gc-collect-default!
    gc-collect-custom!
    is-heap-ptr?
    untag-heap-ptr
    tag-heap-ptr
    scheme_collect_garbage
    scheme_collect_garbage_custom
    scheme_gc_init)
  (import
    (scheme base)
    (scheme16 primitives)
    (scheme16 gc mmap)
    (scheme16 gc stackmap)
    (scheme16 gc immix)
    (scheme16 thread-offsets))
  (begin
    ;; 1. Global GC State & Buffers
    (define *gc-scratch-page* (ptr-null))
    (define *worklist-buf* (ptr-null))
    (define *worklist-head* 0)
    (define *worklist-tail* 0)
    (define *worklist-cap* 8192)
    (define *gc-initialized?* #f)

    (define (worklist-reset!)
      (set! *worklist-head* 0)
      (set! *worklist-tail* 0))

    (define (worklist-empty?)
      (= *worklist-head* *worklist-tail*))

    (define (worklist-push! hdr-ptr)
      (if (< *worklist-tail* *worklist-cap*)
          (begin
            (ptr-write-u64! *worklist-buf* (* *worklist-tail* 8) hdr-ptr)
            (set! *worklist-tail* (+ *worklist-tail* 1)))
          (error "GC scan worklist overflow")))

    (define (worklist-pop!)
      (let ((res (ptr-read-u64 *worklist-buf* (* *worklist-head* 8))))
        (set! *worklist-head* (+ *worklist-head* 1))
        res))

    ;; 2. Object Tagging & Header Decoding
    (define (is-heap-ptr? val)
      (u64=? (u64-and (object->raw-ptr val) 7) 1))

    (define (untag-heap-ptr val)
      (ptr- (object->raw-ptr val) 1))

    (define (payload-to-header-ptr payload-ptr)
      (ptr- payload-ptr 8))

    (define (header-to-payload-ptr hdr-ptr)
      (ptr+ hdr-ptr 8))

    (define (tag-heap-ptr payload-ptr)
      (raw-ptr->object (ptr+ payload-ptr 1)))

    (define *forwarding-bit* (u64-shift-left 1 63))
    (define *forwarding-mask* (u64-not (u64-shift-left 1 63)))
    (define (get-object-type hdr)
      (ptr->fixnum (u64-and hdr 15)))

    (define (get-payload-size hdr)
      (ptr->fixnum (u64-and (u64-shift-right hdr 4) 4294967295)))

    (define (is-forwarded? hdr)
      (u64=? (u64-and hdr *forwarding-bit*) *forwarding-bit*))

    (define (get-forwarded-val hdr)
      (raw-ptr->object (u64-and hdr *forwarding-mask*)))

    ;; 3. Nursery and Mature Space Membership
    (define (is-in-mature-space? raw-ptr)
      (and (not (ptr-null? (immix-space-start)))
           (ptr>=? raw-ptr (immix-space-start))
           (ptr<? raw-ptr (ptr+ (immix-space-start) (immix-space-size)))))

    (define (is-in-any-nursery? raw-ptr)
      (if (ptr-null? *gc-scratch-page*)
          #f
          (let ((num-t (k-get-active-threads *gc-scratch-page* 64)))
            (let loop ((i 0))
              (if (< i num-t)
                  (let ((t (ptr-read-u64 *gc-scratch-page* (* i 8))))
                    (let ((n-start (ptr-read-u64 t thread-offset-nursery-start))
                          (n-end (ptr-read-u64 t thread-offset-nursery-end)))
                      (if (and (ptr>=? raw-ptr n-start) (ptr<? raw-ptr n-end))
                          #t
                          (loop (+ i 1)))))
                  #f)))))

    ;; 4. Object Promotion (Stop-and-Copy Evacuation into Immix)
    (define (evacuate-nursery-object val)
      (let* ((payload-ptr (untag-heap-ptr val))
             (hdr-ptr (payload-to-header-ptr payload-ptr))
             (hdr (ptr-read-u64 hdr-ptr 0)))
        (if (is-forwarded? hdr)
            (get-forwarded-val hdr)
            (let* ((type (get-object-type hdr))
                   (payload-sz (get-payload-size hdr))
                   (alloc-sz (* (quotient (+ payload-sz (if (= type 2) 8 7)) 8) 8))
                   (total-sz (+ alloc-sz 8))
                   (new-hdr (immix-alloc total-sz)))
              (let copy-l ((off 0))
                (if (< off total-sz)
                    (begin
                      (ptr-write-u64! new-hdr off (ptr-read-u64 hdr-ptr off))
                      (copy-l (+ off 8)))))
              (let* ((new-payload (header-to-payload-ptr new-hdr))
                     (new-val (tag-heap-ptr new-payload)))
                (ptr-write-u64! hdr-ptr 0 (u64-or (object->raw-ptr new-val) *forwarding-bit*))
                (worklist-push! new-hdr)
                new-val)))))

    ;; 5. Single Object Slot Scanner
    (define (scan-slot! base off)
      (let ((val (raw-ptr->object (ptr-read-u64 base off))))
        (if (is-heap-ptr? val)
            (let ((raw-p (untag-heap-ptr val)))
              (if (is-in-any-nursery? raw-p)
                  (let ((new-val (evacuate-nursery-object val)))
                    (ptr-write-u64! base off (object->raw-ptr new-val))))))))

    (define (scan-single-object! hdr-addr)
      (let* ((hdr (ptr-read-u64 hdr-addr 0))
             (type (get-object-type hdr))
             (payload-sz (get-payload-size hdr))
             (payload-ptr (header-to-payload-ptr hdr-addr)))
        (cond
          ((or (= type 0) (= type 8) (= type 9)) ; PAIR, RATIONAL, COMPLEX
           (scan-slot! payload-ptr 0)
           (scan-slot! payload-ptr 8))
          ((= type 1) ; CLOSURE
           (let ((captured-count (- (quotient payload-sz 8) 1)))
             (let loop ((i 0))
               (if (< i captured-count)
                   (begin
                     (scan-slot! payload-ptr (+ 8 (* i 8)))
                     (loop (+ i 1)))))))
          ((= type 4) ; VECTOR
           (let ((elem-count (quotient payload-sz 8)))
             (let loop ((i 0))
               (if (< i elem-count)
                   (begin
                     (scan-slot! payload-ptr (* i 8))
                     (loop (+ i 1)))))))
          ((or (= type 7) (= type 10)) ; PORT, THREAD
           (scan-slot! payload-ptr 8))
          (else #f))))

    (define (drain-worklist!)
      (let loop ()
        (if (not (worklist-empty?))
            (let ((hdr (worklist-pop!)))
              (scan-single-object! hdr)
              (loop)))))

    ;; 6. Reset Thread Nurseries
    (define (reset-all-nurseries!)
      (let ((num-t (k-get-active-threads *gc-scratch-page* 64)))
        (let loop ((i 0))
          (if (< i num-t)
              (let ((t (ptr-read-u64 *gc-scratch-page* (* i 8))))
                (let ((n-start (ptr-read-u64 t thread-offset-nursery-start)))
                  (ptr-write-u64! t thread-offset-nursery-free n-start)
                  (loop (+ i 1))))))))

    ;; 7. Minor Collection Cycle
    (define (gc-minor!)
      (worklist-reset!)
      (let ((num-t (k-get-active-threads *gc-scratch-page* 64)))
        (let loop ((i 0))
          (if (< i num-t)
              (let ((t (ptr-read-u64 *gc-scratch-page* (* i 8))))
                (gc-trace-thread-roots! t (lambda (slot) (scan-slot! slot 0)))
                (loop (+ i 1))))))
      (gc-trace-global-roots! (lambda (slot) (scan-slot! slot 0)))
      (drain-worklist!)
      (reset-all-nurseries!))

    ;; 8. Major Collection Cycle (Mark, Sweep & Compacting Resize)
    (define (major-mark-slot! base off)
      (let ((val (raw-ptr->object (ptr-read-u64 base off))))
        (if (is-heap-ptr? val)
            (let ((raw-p (untag-heap-ptr val)))
              (if (is-in-mature-space? raw-p)
                  (let* ((hdr-addr (payload-to-header-ptr raw-p))
                         (hdr (ptr-read-u64 hdr-addr 0))
                         (type (get-object-type hdr))
                         (payload-sz (get-payload-size hdr))
                         (alloc-sz (* (quotient (+ payload-sz (if (= type 2) 8 7)) 8) 8))
                         (total-sz (+ alloc-sz 8)))
                    (immix-mark-lines! hdr-addr total-sz)
                    (worklist-push! hdr-addr)))))))

    (define (major-scan-single-object! hdr-addr)
      (let* ((hdr (ptr-read-u64 hdr-addr 0))
             (type (get-object-type hdr))
             (payload-sz (get-payload-size hdr))
             (payload-ptr (header-to-payload-ptr hdr-addr)))
        (cond
          ((or (= type 0) (= type 8) (= type 9))
           (major-mark-slot! payload-ptr 0)
           (major-mark-slot! payload-ptr 8))
          ((= type 1)
           (let ((captured-count (- (quotient payload-sz 8) 1)))
             (let loop ((i 0))
               (if (< i captured-count)
                   (begin
                     (major-mark-slot! payload-ptr (+ 8 (* i 8)))
                     (loop (+ i 1)))))))
          ((= type 4)
           (let ((elem-count (quotient payload-sz 8)))
             (let loop ((i 0))
               (if (< i elem-count)
                   (begin
                     (major-mark-slot! payload-ptr (* i 8))
                     (loop (+ i 1)))))))
          ((or (= type 7) (= type 10))
           (major-mark-slot! payload-ptr 8))
          (else #f))))

    (define (drain-major-worklist!)
      (let loop ()
        (if (not (worklist-empty?))
            (let ((hdr (worklist-pop!)))
              (major-scan-single-object! hdr)
              (loop)))))

    (define (gc-major!)
      ;; Step 1: Evacuate nurseries first
      (gc-minor!)
      ;; Step 2: Mark Immix lines from all live roots
      (worklist-reset!)
      (let ((num-t (k-get-active-threads *gc-scratch-page* 64)))
        (let loop ((i 0))
          (if (< i num-t)
              (let ((t (ptr-read-u64 *gc-scratch-page* (* i 8))))
                (gc-trace-thread-roots! t (lambda (slot) (major-mark-slot! slot 0)))
                (loop (+ i 1))))))
      (gc-trace-global-roots! (lambda (slot) (major-mark-slot! slot 0)))
      (drain-major-worklist!)
      ;; Step 3: Sweep unmarked blocks & lines
      (immix-sweep!))

    ;; 9. Collector Initialization
    (define (gc-init! old-gen-bytes nursery-bytes)
      (if (not *gc-initialized?*)
          (begin
            (gc-init-stackmaps!)
            (set! *gc-scratch-page* (gc-alloc-pages 1))
            (set! *worklist-buf* (gc-alloc-pages 16))
            (set! *worklist-cap* 8192)
            (worklist-reset!)
            (immix-init! old-gen-bytes)
            (set! *gc-initialized?* #t))))

    ;; 10. Public & C Entry Points
    (define (gc-collect-default!)
      (gc-minor!))

    (define (gc-collect-custom! type debug)
      (if (or (eq? type 'major) (and (not (eq? type 'minor)) (not (eq? type #f))))
          (gc-major!)
          (gc-minor!)))

    (define-c-export (scheme_gc_init (old-gen-bytes i64) (nursery-bytes i64)) -> i32
      (gc-init! old-gen-bytes nursery-bytes)
      0)

    (define-c-export (scheme_collect_garbage) -> void
      (gc-minor!))

    (define-c-export (scheme_collect_garbage_custom (type obj) (debug obj)) -> i64
      (gc-collect-custom! type debug)
      0)
  ))

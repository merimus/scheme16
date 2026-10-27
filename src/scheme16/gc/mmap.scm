;;; Pure Scheme Page Allocator / Memory Provider with Pluggable Backend
;;; Defaults to POSIX mmap/munmap via zero-allocation leaf FFI;
;;; Pluggable via (register-page-provider! alloc-fn free-fn) for freestanding kernels (e.g. SAGOS PMM).

(define-library (scheme16 gc mmap)
  (export
    c-mmap
    c-munmap
    register-page-provider!
    mmap-alloc-pages
    mmap-free-pages
    gc-alloc-pages
    gc-free-pages
    gc-page-valid?
    PAGE-SIZE
    PAGE-SHIFT)
  (import (scheme base)
          (scheme16 primitives))
  (begin

    (define PAGE-SIZE 4096)
    (define PAGE-SHIFT 12)

    ;; POSIX Leaf FFI
    (define-foreign-leaf c-mmap (raw-ptr u64 int int int int) raw-ptr "mmap")
    (define-foreign-leaf c-munmap (raw-ptr u64) int "munmap")

    (define (gc-page-valid? p)
      (and (not (ptr-null? p))
           (not (ptr=? p (ptr- (ptr-null) 1)))))

    ;; Default POSIX mmap allocator
    ;; PROT_READ (1) | PROT_WRITE (2) = 3
    ;; MAP_PRIVATE (2) | MAP_ANONYMOUS (0x20) = 0x22
    (define (mmap-alloc-pages num-pages)
      (let* ((bytes (* num-pages PAGE-SIZE))
             (p (c-mmap (ptr-null) bytes 3 #x22 -1 0)))
        (if (gc-page-valid? p)
            p
            (ptr-null))))

    (define (mmap-free-pages ptr num-pages)
      (if (and (gc-page-valid? ptr) (> num-pages 0))
          (c-munmap ptr (* num-pages PAGE-SIZE))
          0))

    ;; Pluggable page provider hooks
    (define *custom-alloc-fn* #f)
    (define *custom-free-fn* #f)

    (define (register-page-provider! alloc-fn free-fn)
      (set! *custom-alloc-fn* alloc-fn)
      (set! *custom-free-fn* free-fn))

    (define (gc-alloc-pages num-pages)
      (if *custom-alloc-fn*
          (*custom-alloc-fn* num-pages)
          (mmap-alloc-pages num-pages)))

    (define (gc-free-pages ptr num-pages)
      (if *custom-free-fn*
          (*custom-free-fn* ptr num-pages)
          (mmap-free-pages ptr num-pages)))
  ))

(define-library
  (scheme16 gc immix)
  (export
    immix-configure!
    immix-block-shift
    immix-line-shift
    immix-block-size
    immix-line-size
    immix-lines-per-block
    IMMIX-BLOCK-FREE
    IMMIX-BLOCK-RECYCLABLE
    IMMIX-BLOCK-FULL
    immix-init!
    immix-destroy!
    immix-space-start
    immix-space-size
    immix-block-count
    immix-alloc
    immix-local-cursor
    immix-local-limit
    immix-reset-local-tlab!
    immix-mark-lines!
    immix-sweep!
    immix-block-state
    immix-line-marked?
    immix-allocated-bytes
    immix-available-bytes
    immix-highest-used-block
  )
  (import
    (scheme base)
    (scheme16 primitives)
    (scheme16 gc mmap)
  )
  (begin
    (define IMMIX-BLOCK-FREE 0)
    (define IMMIX-BLOCK-RECYCLABLE 1)
    (define IMMIX-BLOCK-FULL 2)
    (define *immix-block-shift* 15)
    (define *immix-line-shift* 8)
    (define (immix-block-shift) *immix-block-shift*)
    (define (immix-line-shift) *immix-line-shift*)
    (define (shift-left-1 n)
      (let loop ((count n) (res 1))
        (if (<= count 0)
            res
            (loop (- count 1) (+ res res)))))
    (define (immix-block-size)
      (shift-left-1 *immix-block-shift*))
    (define (immix-line-size)
      (shift-left-1 *immix-line-shift*))
    (define (immix-lines-per-block)
      (shift-left-1 (- *immix-block-shift* *immix-line-shift*)))
    (define (immix-configure! block-shift line-shift)
      (set! *immix-block-shift* block-shift)
      (set! *immix-line-shift* line-shift)
    )
    (define *immix-space-start* (ptr-null))
    (define *immix-space-size* 0)
    (define *immix-block-count* 0)
    (define *immix-heap-pages* 0)
    (define *immix-meta-start* (ptr-null))
    (define *immix-meta-pages* 0)
    (define *immix-line-marks* (ptr-null))
    (define *immix-mark-line-marks* (ptr-null))
    (define *immix-block-state* (ptr-null))
    (define *immix-block-next-hole* (ptr-null))
    (define *immix-block-current* 0)
    (define *immix-highest-used-block* 0)
    (define *immix-allocated-bytes* 0)
    (define *immix-local-cursor* (ptr-null))
    (define *immix-local-limit* (ptr-null))
    (define (immix-space-start) *immix-space-start*)
    (define (immix-space-size) *immix-space-size*)
    (define (immix-block-count) *immix-block-count*)
    (define (immix-local-cursor) *immix-local-cursor*)
    (define (immix-local-limit) *immix-local-limit*)
    (define (immix-allocated-bytes) *immix-allocated-bytes*)
    (define (immix-highest-used-block)
      *immix-highest-used-block*
    )
    (define (immix-reset-local-tlab!)
      (set! *immix-local-cursor* (ptr-null))
      (set! *immix-local-limit* (ptr-null))
    )
    (define (immix-init! requested-bytes)
      (let* ((blk-sz (immix-block-size))
          (num-blocks
            (quotient (+ requested-bytes (- blk-sz 1)) blk-sz))
          (total-bytes (* num-blocks blk-sz))
          (heap-pages (quotient (+ total-bytes 4095) 4096)))
        (set! *immix-space-size* total-bytes)
        (set! *immix-block-count* num-blocks)
        (set! *immix-heap-pages* heap-pages)
        (set! *immix-space-start* (gc-alloc-pages heap-pages))
        (let* ((lines-per-blk (immix-lines-per-block))
            (total-lines (* num-blocks lines-per-blk))
            (off-line-marks 0)
            (off-mark-line-marks (+ off-line-marks total-lines))
            (off-block-state (+ off-mark-line-marks total-lines))
            (off-block-next-hole (+ off-block-state num-blocks))
            (total-meta-bytes (+ off-block-next-hole (* num-blocks 4)))
            (meta-pages (quotient (+ total-meta-bytes 4095) 4096))
            (meta-mem (gc-alloc-pages meta-pages)))
          (set! *immix-meta-pages* meta-pages)
          (set! *immix-meta-start* meta-mem)
          (set! *immix-line-marks* (ptr+ meta-mem off-line-marks))
          (set!
            *immix-mark-line-marks*
            (ptr+ meta-mem off-mark-line-marks))
          (set! *immix-block-state* (ptr+ meta-mem off-block-state))
          (set!
            *immix-block-next-hole*
            (ptr+ meta-mem off-block-next-hole))
          (let loop-l ((i 0))
            (if
              (< i total-lines)
              (begin
                (ptr-write-u8! *immix-line-marks* i 0)
                (ptr-write-u8! *immix-mark-line-marks* i 0)
                (loop-l (+ i 1))
              ))
          )
          (let loop-b ((b 0))
            (if
              (< b num-blocks)
              (begin
                (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-FREE)
                (ptr-write-u32! *immix-block-next-hole* (* b 4) 0)
                (loop-b (+ b 1))
              ))
          )
          (set! *immix-block-current* 0)
          (set! *immix-highest-used-block* 0)
          (set! *immix-allocated-bytes* 0)
          (immix-reset-local-tlab!)
        )
      )
    )
    (define (immix-destroy!)
      (if
        (not (ptr-null? *immix-space-start*))
        (begin
          (gc-free-pages *immix-space-start* *immix-heap-pages*)
          (set! *immix-space-start* (ptr-null))
          (set! *immix-space-size* 0)
          (set! *immix-block-count* 0)
          (set! *immix-heap-pages* 0)
        ))
      (if
        (not (ptr-null? *immix-meta-start*))
        (begin
          (gc-free-pages *immix-meta-start* *immix-meta-pages*)
          (set! *immix-meta-start* (ptr-null))
          (set! *immix-meta-pages* 0)
          (set! *immix-line-marks* (ptr-null))
          (set! *immix-mark-line-marks* (ptr-null))
          (set! *immix-block-state* (ptr-null))
          (set! *immix-block-next-hole* (ptr-null))
        ))
      (immix-reset-local-tlab!)
    )
    (define (immix-block-state b)
      (if
        (and (>= b 0) (< b *immix-block-count*))
        (ptr-read-u8 *immix-block-state* b)
        -1)
    )
    (define (immix-line-marked? g-line)
      (let ((total-lines
  (* *immix-block-count* (immix-lines-per-block))))
        (if
          (and (>= g-line 0) (< g-line total-lines))
          (= (ptr-read-u8 *immix-line-marks* g-line) 1)
          #f)
      )
    )
    (define (immix-alloc requested-size)
      (let* ((sz (* (quotient (+ requested-size 7) 8) 8))
          (blk-sz (immix-block-size))
          (line-sz (immix-line-size))
          (lines-per-blk (immix-lines-per-block)))
        (if
          (and
            (not (ptr-null? *immix-local-cursor*))
            (ptr<=? (ptr+ *immix-local-cursor* sz) *immix-local-limit*))
          (let ((res *immix-local-cursor*))
            (set! *immix-local-cursor* (ptr+ *immix-local-cursor* sz))
            (set!
              *immix-allocated-bytes*
              (+ *immix-allocated-bytes* sz))
            res
          )
          (if
            (<= sz blk-sz)
            (immix-alloc-medium-or-small
              sz
              blk-sz
              line-sz
              lines-per-blk)
            (immix-alloc-large sz blk-sz line-sz lines-per-blk)))
      )
    )
    (define (immix-alloc-medium-or-small
  sz
  blk-sz
  line-sz
  lines-per-blk)
      (let loop-block ((pass 0))
        (if
          (>= pass 2)
          (ptr-null)
          (let* ((start-b (if (= pass 0) *immix-block-current* 0))
              (end-b
                (if (= pass 0) *immix-block-count* *immix-block-current*)))
            (let b-loop ((b start-b))
              (if
                (< b end-b)
                (let ((st (ptr-read-u8 *immix-block-state* b)))
                  (cond
                    ((= st IMMIX-BLOCK-FREE)
                      (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-FULL)
                      (ptr-write-u32!
                        *immix-block-next-hole*
                        (* b 4)
                        lines-per-blk)
                      (let* ((base-line (* b lines-per-blk)))
                        (let ml ((l 0))
                          (if
                            (< l lines-per-blk)
                            (begin
                              (ptr-write-u8! *immix-line-marks* (+ base-line l) 1)
                              (ml (+ l 1))
                            ))
                        )
                      )
                      (if
                        (> b *immix-highest-used-block*)
                        (set! *immix-highest-used-block* b))
                      (set! *immix-block-current* (+ b 1))
                      (if
                        (>= *immix-block-current* *immix-block-count*)
                        (set! *immix-block-current* 0))
                      (let* ((blk-start (ptr+ *immix-space-start* (* b blk-sz)))
                          (res blk-start))
                        (set! *immix-local-cursor* (ptr+ blk-start sz))
                        (set! *immix-local-limit* (ptr+ blk-start blk-sz))
                        (set!
                          *immix-allocated-bytes*
                          (+ *immix-allocated-bytes* sz))
                        res
                      ))
                    ((= st IMMIX-BLOCK-RECYCLABLE)
                      (let* ((next-h (ptr-read-u32 *immix-block-next-hole* (* b 4)))
                          (base-line (* b lines-per-blk))
                          (hole-res
                            (find-hole-in-block
                              b
                              next-h
                              base-line
                              lines-per-blk
                              sz
                              line-sz)))
                        (if hole-res hole-res (b-loop (+ b 1)))
                      ))
                    (else (b-loop (+ b 1)))
                  )
                )
                (loop-block (+ pass 1)))
            )
          ))
      )
    )
    (define (find-hole-in-block
  b
  next-h
  base-line
  lines-per-blk
  sz
  line-sz)
      (let loop-l ((l next-h))
        (if
          (>= l lines-per-blk)
          (begin
            (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-FULL)
            (ptr-write-u32!
              *immix-block-next-hole*
              (* b 4)
              lines-per-blk)
            #f
          )
          (let skip-occ ((curr l))
            (if
              (and
                (< curr lines-per-blk)
                (= (ptr-read-u8 *immix-line-marks* (+ base-line curr)) 1))
              (skip-occ (+ curr 1))
              (if
                (>= curr lines-per-blk)
                (begin
                  (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-FULL)
                  (ptr-write-u32!
                    *immix-block-next-hole*
                    (* b 4)
                    lines-per-blk)
                  #f
                )
                (let* ((hole-start curr)
                    (hole-end
                      (let find-end ((e curr))
                        (if
                          (and
                            (< e lines-per-blk)
                            (= (ptr-read-u8 *immix-line-marks* (+ base-line e)) 0))
                          (find-end (+ e 1))
                          e)
                      ))
                    (hole-lines (- hole-end hole-start))
                    (hole-bytes (* hole-lines line-sz)))
                  (if
                    (>= hole-bytes sz)
                    (begin
                      (ptr-write-u32! *immix-block-next-hole* (* b 4) hole-end)
                      (if
                        (>= hole-end lines-per-blk)
                        (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-FULL))
                      (let mark-l ((idx hole-start))
                        (if
                          (< idx hole-end)
                          (begin
                            (ptr-write-u8! *immix-line-marks* (+ base-line idx) 1)
                            (mark-l (+ idx 1))
                          ))
                      )
                      (if
                        (> b *immix-highest-used-block*)
                        (set! *immix-highest-used-block* b))
                      (let* ((blk-start
  (ptr+ *immix-space-start* (* b (immix-block-size))))
                          (hole-ptr (ptr+ blk-start (* hole-start line-sz)))
                          (res hole-ptr))
                        (set! *immix-local-cursor* (ptr+ hole-ptr sz))
                        (set! *immix-local-limit* (ptr+ hole-ptr hole-bytes))
                        (set!
                          *immix-allocated-bytes*
                          (+ *immix-allocated-bytes* sz))
                        res
                      )
                    )
                    (loop-l hole-end))
                )))
          ))
      )
    )
    (define (immix-mark-lines! obj-addr total-size)
      (if
        (and
          (not (ptr-null? *immix-space-start*))
          (ptr>=? obj-addr *immix-space-start*)
          (ptr<?
            obj-addr
            (ptr+ *immix-space-start* *immix-space-size*)))
        (let* ((line-sz (immix-line-size))
            (total-lines
              (* *immix-block-count* (immix-lines-per-block)))
            (start-off (ptr-diff obj-addr *immix-space-start*))
            (end-off (- (+ start-off total-size) 1))
            (start-line (quotient start-off line-sz))
            (end-line (quotient end-off line-sz)))
          (let loop ((g start-line))
            (if
              (and (<= g end-line) (< g total-lines))
              (begin
                (ptr-write-u8! *immix-mark-line-marks* g 1)
                (loop (+ g 1))
              ))
          )
        ))
    )
    (define (immix-sweep!)
      (let* ((limit-b
  (min (+ *immix-highest-used-block* 1) *immix-block-count*))
          (lines-per-blk (immix-lines-per-block))
          (line-sz (immix-line-size))
          (total-live-lines 0)
          (new-highest 0))
        (let loop-b ((b 0))
          (if
            (< b limit-b)
            (let* ((base-line (* b lines-per-blk)) (live-lines 0))
              (let loop-l ((l 0))
                (if
                  (< l lines-per-blk)
                  (let* ((g (+ base-line l))
                      (m (ptr-read-u8 *immix-mark-line-marks* g)))
                    (ptr-write-u8! *immix-line-marks* g m)
                    (ptr-write-u8! *immix-mark-line-marks* g 0)
                    (if (= m 1) (set! live-lines (+ live-lines 1)))
                    (loop-l (+ l 1))
                  ))
              )
              (ptr-write-u32! *immix-block-next-hole* (* b 4) 0)
              (cond
                ((= live-lines 0)
                  (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-FREE))
                ((< live-lines lines-per-blk)
                  (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-RECYCLABLE)
                  (set! new-highest b))
                (else
                  (ptr-write-u8! *immix-block-state* b IMMIX-BLOCK-FULL)
                  (set! new-highest b))
              )
              (set! total-live-lines (+ total-live-lines live-lines))
              (loop-b (+ b 1))
            ))
        )
        (set! *immix-highest-used-block* new-highest)
        (set! *immix-block-current* 0)
        (set! *immix-allocated-bytes* (* total-live-lines line-sz))
        (immix-reset-local-tlab!)
      )
    )
    (define (immix-available-bytes)
      (let* ((blk-sz (immix-block-size))
          (line-sz (immix-line-size))
          (lines-per-blk (immix-lines-per-block))
          (total-avail 0))
        (let loop ((b 0))
          (if
            (< b *immix-block-count*)
            (begin
              (let ((st (ptr-read-u8 *immix-block-state* b)))
                (cond
                  ((= st IMMIX-BLOCK-FREE)
                    (set! total-avail (+ total-avail blk-sz)))
                  ((= st IMMIX-BLOCK-RECYCLABLE)
                    (let* ((base-line (* b lines-per-blk)) (hole-lines 0))
                      (let scan-l ((l 0))
                        (if
                          (< l lines-per-blk)
                          (begin
                            (if
                              (= (ptr-read-u8 *immix-line-marks* (+ base-line l)) 0)
                              (set! hole-lines (+ hole-lines 1)))
                            (scan-l (+ l 1))
                          ))
                      )
                      (set! total-avail (+ total-avail (* hole-lines line-sz)))
                    ))
                )
              )
              (loop (+ b 1))
            ))
        )
        total-avail
      )
    )
    (define (immix-alloc-large sz blk-sz line-sz lines-per-blk)
      (let* ((blocks-needed (quotient (+ sz (- blk-sz 1)) blk-sz)))
        (let loop-b ((b 0))
          (if
            (> (+ b blocks-needed) *immix-block-count*)
            (ptr-null)
            (let check-contiguous ((k 0))
              (if
                (< k blocks-needed)
                (if
                  (=
                    (ptr-read-u8 *immix-block-state* (+ b k))
                    IMMIX-BLOCK-FREE)
                  (check-contiguous (+ k 1))
                  (loop-b (+ b k 1)))
                (begin
                  (let mark-blocks ((m 0))
                    (if
                      (< m blocks-needed)
                      (let ((cur-b (+ b m)))
                        (ptr-write-u8! *immix-block-state* cur-b IMMIX-BLOCK-FULL)
                        (ptr-write-u32!
                          *immix-block-next-hole*
                          (* cur-b 4)
                          lines-per-blk)
                        (let* ((base-line (* cur-b lines-per-blk)))
                          (let ml ((l 0))
                            (if
                              (< l lines-per-blk)
                              (begin
                                (ptr-write-u8! *immix-line-marks* (+ base-line l) 1)
                                (ml (+ l 1))
                              ))
                          )
                        )
                        (mark-blocks (+ m 1))
                      ))
                  )
                  (let ((last-b (+ b blocks-needed -1)))
                    (if
                      (> last-b *immix-highest-used-block*)
                      (set! *immix-highest-used-block* last-b))
                  )
                  (let* ((res (ptr+ *immix-space-start* (* b blk-sz))))
                    (set!
                      *immix-allocated-bytes*
                      (+ *immix-allocated-bytes* sz))
                    res
                  )
                ))
            ))
        )
      )
    )
  )
)

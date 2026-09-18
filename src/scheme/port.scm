;;; Buffered Port and I/O Implementation in Scheme

;; POSIX open flags and file permissions
(define open-rdonly 0)
(define open-wronly 1)
(define open-creat  64)
(define open-trunc  512)
(define open-output-flags 577) ;; O_WRONLY | O_CREAT | O_TRUNC (1 | 64 | 512)
(define file-mode-rw-all 438) ;; 0666 octal

;; Port record vector slot indices (hot-path vector-ref/vector-set!)
;; Record layout: [0: rtd, 1: type, 2: fd, 3: is-input?, 4: is-closed?, 5: name,
;;                 6: read-buffer, 7: read-pos, 8: read-limit, 9: write-buffer, 10: write-pos]
(define port-slot-read-buffer  6)
(define port-slot-read-pos     7)
(define port-slot-read-limit   8)
(define port-slot-write-buffer 9)
(define port-slot-write-pos    10)

(define-record-type port
  (make-port fd is-input? is-closed? name read-buffer read-pos read-limit write-buffer write-pos)
  port?
  (fd port-fd)
  (is-input? port-is-input?)
  (is-closed? port-is-closed? set-port-closed!)
  (name port-name)
  (read-buffer port-read-buffer set-port-read-buffer!)
  (read-pos port-read-pos set-port-read-pos!)
  (read-limit port-read-limit set-port-read-limit!)
  (write-buffer port-write-buffer set-port-write-buffer!)
  (write-pos port-write-pos set-port-write-pos!))

(define (input-port? x)
  (and (port? x) (port-is-input? x)))

(define (output-port? x)
  (and (port? x) (not (port-is-input? x))))

(define stdin-port (make-port 0 #t #f "<stdin>" (make-bytevector 65536 0) 0 0 #f 0))
(define stdout-port (make-port 1 #f #f "<stdout>" #f 0 0 (make-bytevector 65536 0) 0))

;; Global parameters for current input/output ports
(define current-input-port
  (let ((p-init stdin-port))
    (make-parameter p-init
                    (lambda (new-port)
                      (if (port? new-port)
                          new-port
                          (error 'current-input-port_expects_port new-port))))))

(define current-output-port
  (let ((p-init stdout-port))
    (make-parameter p-init
                    (lambda (new-port)
                      (if (port? new-port)
                          new-port
                          (error 'current-output-port_expects_port new-port))))))
(define stderr-port (make-port 2 #f #f "<stderr>" #f 0 0 #f 0))

(define current-error-port
  (let ((p-init stderr-port))
    (make-parameter p-init
                    (lambda (new-port)
                      (if (port? new-port)
                          new-port
                          (error 'current-error-port_expects_port new-port))))))
(define (open-input-file filename)
  (let ((fd (sys-open filename open-rdonly 0)))
    (if (< fd 0)
        #f
        (make-port fd #t #f filename (make-bytevector 65536 0) 0 0 #f 0))))

(define (open-binary-input-file filename)
  (open-input-file filename))

(define (open-output-file filename)
  (let ((fd (sys-open filename open-output-flags file-mode-rw-all)))
    (if (< fd 0)
        #f
        (make-port fd #f #f filename #f 0 0 (make-bytevector 65536 0) 0))))

(define (open-binary-output-file filename)
  (open-output-file filename))

(define (close-port p)
  (if (port? p)
      (if (not (port-is-closed? p))
          (begin
            (if (not (port-is-input? p))
                (flush-output-port p)
                (void))
            (if (>= (port-fd p) 0)
                (sys-close (port-fd p))
                (void))
            (set-port-closed! p #t)
            (void))
          (void))
      (error 'close-port_expects_port p)))

(define (close-input-port p) (close-port p))
(define (close-output-port p) (close-port p))

(define (eof-object)
  (%eof-object))

(define (eof-object? obj)
  (eq? obj (%eof-object)))

;; Buffered Read Character
(define (read-char . opt-port)
  (if (null? opt-port)
      (read-char-from-port (current-input-port))
      (read-char-from-port (car opt-port))))

(define (peek-char . opt-port)
  (if (null? opt-port)
      (peek-char-from-port (current-input-port))
      (peek-char-from-port (car opt-port))))

(define (peek-char-from-port p)
  (let ((pos (vector-ref p 7))
        (limit (vector-ref p 8)))
    (if (%bin< pos limit)
        (let ((buf (vector-ref p 6)))
          (if (string? buf)
              (string-ref buf pos)
              (integer->char (bytevector-u8-ref buf pos))))
        (let ((c (read-char-slow p)))
          (if (eof-object? c)
              c
              (begin
                (vector-set! p 7 0)
                c))))))

(define (read-char-from-port p)
  (let ((pos (vector-ref p 7))
        (limit (vector-ref p 8)))
    (if (%bin< pos limit)
        (let ((buf (vector-ref p 6)))
          (vector-set! p 7 (%bin+ pos 1))
          (if (string? buf)
              (string-ref buf pos)
              (integer->char (bytevector-u8-ref buf pos))))
        (read-char-slow p))))

(define (read-char-slow p)
  (if (and (port? p) (port-is-input? p))
      (if (port-is-closed? p)
          (%eof-object)
          (let ((buf (port-read-buffer p)))
            (if (< (port-fd p) 0)
                (%eof-object)
                (let ((buf-len (if buf (bytevector-length buf) 65536)))
                  (let ((n (sys-read (port-fd p) buf 0 buf-len)))
                    (if (<= n 0)
                        (%eof-object)
                        (begin
                          (set-port-read-limit! p n)
                          (set-port-read-pos! p 1)
                          (integer->char (bytevector-u8-ref buf 0)))))))))
      (error 'read-char_expects_input_port p)))

;; Fast Buffered Read Line
(define (read-line . opt-port)
  (let ((p (if (null? opt-port) (current-input-port) (car opt-port))))
    (if (and (port? p) (port-is-input? p))
        (read-line-from-port p)
        (error 'read-line_expects_input_port p))))

(define (read-line-from-port p)
  (if (port-is-closed? p)
      (%eof-object)
      (let loop ((acc-str #f))
        (let ((pos (port-read-pos p))
              (limit (port-read-limit p))
              (buf (port-read-buffer p)))
          (if (< pos limit)
              (if (string? buf)
                  ;; String buffer scanning
                  (let scan ((i pos))
                    (if (< i limit)
                        (let ((c (string-ref-int buf i)))
                          (if (= c 10) ;; \n
                              (let* ((end (if (and (> i pos) (= (string-ref-int buf (- i 1)) 13)) (- i 1) i))
                                     (chunk (substring buf pos end)))
                                (set-port-read-pos! p (+ i 1))
                                (if acc-str (%string-append acc-str chunk) chunk))
                              (scan (+ i 1))))
                        (let ((chunk (substring buf pos limit)))
                          (set-port-read-pos! p limit)
                          (let ((next-acc (if acc-str (%string-append acc-str chunk) chunk)))
                            (if (read-line-refill p)
                                (loop next-acc)
                                next-acc)))))
                  ;; Bytevector buffer scanning
                  (let scan ((i pos))
                    (if (< i limit)
                        (let ((code (bytevector-u8-ref buf i)))
                          (if (= code 10) ;; \n
                              (let* ((end (if (and (> i pos) (= (bytevector-u8-ref buf (- i 1)) 13)) (- i 1) i))
                                     (chunk (%bytevector-slice->string buf pos end)))
                                (set-port-read-pos! p (+ i 1))
                                (if acc-str (%string-append acc-str chunk) chunk))
                              (scan (+ i 1))))
                        (let ((chunk (%bytevector-slice->string buf pos limit)))
                          (set-port-read-pos! p limit)
                          (let ((next-acc (if acc-str (%string-append acc-str chunk) chunk)))
                            (if (read-line-refill p)
                                (loop next-acc)
                                next-acc))))))
              (if (read-line-refill p)
                  (loop acc-str)
                  (if acc-str acc-str (%eof-object))))))))

(define (read-line-refill p)
  (if (< (port-fd p) 0)
      #f
      (let ((buf (port-read-buffer p)))
        (let ((buf-len (if buf (bytevector-length buf) 65536)))
          (let ((n (sys-read (port-fd p) buf 0 buf-len)))
            (if (<= n 0)
                #f
                (begin
                  (set-port-read-limit! p n)
                  (set-port-read-pos! p 0)
                  #t)))))))

;; Buffered Flush Output
(define (flush-output-port . opt-port)
  (let ((p (if (null? opt-port) (current-output-port) (car opt-port))))
    (if (and (port? p) (not (port-is-input? p)))
        (let ((pos (port-write-pos p))
              (buf (port-write-buffer p))
              (fd (port-fd p)))
          (if (and (> pos 0) (>= fd 0))
              (begin
                (sys-write fd buf 0 pos)
                (set-port-write-pos! p 0)
                (void))
              (void)))
        (error 'flush-output-port_expects_output_port p))))

;; Buffered Write Character
(define (write-char char-val . opt-port)
  (if (null? opt-port)
      (write-char-to-port char-val (current-output-port))
      (write-char-to-port char-val (car opt-port))))

(define (write-char-to-port char-val p)
  (let ((code (char->integer char-val))
        (pos (vector-ref p 10))
        (buf (vector-ref p 9)))
    (if (and buf (%bin< (%bin+ pos 1) (bytevector-length buf)))
        (begin
          (bytevector-u8-set! buf pos code)
          (vector-set! p 10 (%bin+ pos 1))
          (void))
        (write-char-slow p code))))

(define (write-char-slow p code)
  (if (and (port? p) (not (port-is-input? p)))
      (if (port-is-closed? p)
          (error 'write-char_port_is_closed p)
          (let ((buf (port-write-buffer p)))
            (if buf
                (let ((pos (port-write-pos p)))
                  (if (< (port-fd p) 0)
                      ;; Grow memory port buffer
                      (let* ((len (bytevector-length buf))
                             (new-buf (make-bytevector (* len 2) 0)))
                        (bytevector-copy! new-buf 0 buf 0 len)
                        (bytevector-u8-set! new-buf pos code)
                        (set-port-write-buffer! p new-buf)
                        (set-port-write-pos! p (+ pos 1))
                        (void))
                      (begin
                        (sys-write (port-fd p) buf 0 pos)
                        (bytevector-u8-set! buf 0 code)
                        (set-port-write-pos! p 1)
                        (void))))
                (let ((fd (port-fd p)))
                  (let ((single-buf (make-bytevector 1 0)))
                    (bytevector-u8-set! single-buf 0 code)
                    (sys-write fd single-buf 0 1)
                    (void))))))
      (error 'write-char_expects_output_port p)))

(define (write-string str . args)
  (let* ((port (if (null? args) (current-output-port) (car args)))
         (args-tail (if (null? args) '() (cdr args)))
         (start (if (null? args-tail) 0 (car args-tail)))
         (args-tail2 (if (null? args-tail) '() (cdr args-tail)))
         (end (if (null? args-tail2) (string-length str) (car args-tail2))))
    (if (and (port? port) (not (port-is-input? port)))
        (if (port-is-closed? port)
            (error 'write-string_port_is_closed port)
            (let ((buf (port-write-buffer port))
                  (fd (port-fd port))
                  (count (- end start)))
              (if buf
                  (if (< fd 0)
                      ;; Memory port buffer write: bulk copy
                      (letrec ((ensure-capacity
                                (lambda (pos needed)
                                  (let ((cap (bytevector-length (port-write-buffer port))))
                                    (if (> (+ pos needed) cap)
                                        (let* ((new-cap (max (* cap 2) (+ pos needed 16)))
                                               (new-buf (make-bytevector new-cap 0)))
                                          (%bytevector-copy! new-buf 0 (port-write-buffer port) 0 pos)
                                          (set-port-write-buffer! port new-buf)
                                          (ensure-capacity pos needed))
                                        (void))))))
                        (let ((pos (port-write-pos port)))
                          (ensure-capacity pos count)
                          (let ((cur-buf (port-write-buffer port)))
                            (%bytevector-copy! cur-buf pos str start end)
                            (set-port-write-pos! port (+ pos count))
                            (void))))
                      ;; File port buffer write & flush (bulk chunk copy)
                      (let ((cap (bytevector-length buf)))
                        (letrec ((loop (lambda (i pos)
                                         (if (< i end)
                                             (let* ((avail (- cap pos))
                                                    (needed (- end i))
                                                    (chunk (if (< needed avail) needed avail)))
                                               (%bytevector-copy! buf pos str i (+ i chunk))
                                               (let ((new-pos (+ pos chunk)))
                                                 (if (= new-pos cap)
                                                     (begin
                                                       (sys-write fd buf 0 cap)
                                                       (loop (+ i chunk) 0))
                                                     (loop (+ i chunk) new-pos))))
                                             (begin
                                               (set-port-write-pos! port pos)
                                               (void))))))
                          (loop start (port-write-pos port)))))
                  ;; Unbuffered write
                  (if (< fd 0)
                      (let* ((init-cap (max 1024 (+ count 16)))
                             (new-buf (make-bytevector init-cap 0)))
                        (%bytevector-copy! new-buf 0 str start end)
                        (set-port-write-buffer! port new-buf)
                        (set-port-write-pos! port count)
                        (void))
                      (letrec ((loop (lambda (i)
                                       (if (< i end)
                                           (let ((single-buf (make-bytevector 1 0)))
                                             (bytevector-u8-set! single-buf 0 (string-ref-int str i))
                                             (sys-write fd single-buf 0 1)
                                             (loop (+ i 1)))
                                           (void)))))
                        (loop start))))))
        (error 'write-string_expects_output_port port))))

(define (bytevector-copy! to at from . opt-args)
  (let* ((from-len (bytevector-length from))
         (start (if (null? opt-args) 0 (car opt-args)))
         (end (if (or (null? opt-args) (null? (cdr opt-args))) from-len (cadr opt-args))))
    (%bytevector-copy! to at from start end)))

(define (bytevector-slice->string bv start end)
  (%bytevector-slice->string bv start end))

(define (open-input-string str)
  (make-port -1 #t #f "<string-input-port>" str 0 (string-length str) #f 0))

(define (open-output-string)
  (make-port -1 #f #f "<string-output-port>" #f 0 0 (make-bytevector 1024 0) 0))

(define (get-output-string p)
  (if (and (port? p) (not (port-is-input? p)) (< (port-fd p) 0))
      (bytevector-slice->string (port-write-buffer p) 0 (port-write-pos p))
      (error 'get-output-string_expects_output_memory_port p)))

(define (open-input-bytevector bv)
  (make-port -1 #t #f "<bytevector-input-port>" bv 0 (bytevector-length bv) #f 0))

(define (open-output-bytevector)
  (make-port -1 #f #f "<bytevector-output-port>" #f 0 0 (make-bytevector 1024 0) 0))

(define (get-output-bytevector p)
  (if (and (port? p) (not (port-is-input? p)) (< (port-fd p) 0))
      (let* ((len (port-write-pos p))
             (buf (port-write-buffer p))
             (res (make-bytevector len 0)))
        (bytevector-copy! res 0 buf 0 len)
        res)
      (error 'get-output-bytevector_expects_output_memory_port p)))

(define (write-u8 byte . opt-port)
  (let ((p (if (null? opt-port) (current-output-port) (car opt-port))))
    (write-char-to-port (integer->char (logand byte 255)) p)))

(define (read-u8 . opt-port)
  (let* ((p (if (null? opt-port) (current-input-port) (car opt-port)))
         (c (read-char-from-port p)))
    (if (eof-object? c)
        c
        (char->integer c))))

(define (write-bytevector bv . args)
  (let* ((port (if (null? args) (current-output-port) (car args)))
         (args-tail (if (null? args) '() (cdr args)))
         (start (if (null? args-tail) 0 (car args-tail)))
         (args-tail2 (if (null? args-tail) '() (cdr args-tail)))
         (end (if (null? args-tail2) (bytevector-length bv) (car args-tail2))))
    (letrec ((loop (lambda (i)
                     (if (< i end)
                         (begin
                           (write-u8 (bytevector-u8-ref bv i) port)
                           (loop (+ i 1)))
                         (void)))))
      (loop start))))



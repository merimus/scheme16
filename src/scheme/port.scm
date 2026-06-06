;;; Buffered Port and I/O Implementation in Scheme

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

(define stdin-port (make-port 0 #t #f "<stdin>" (make-bytevector 1024 0) 0 0 #f 0))
(define stdout-port (make-port 1 #f #f "<stdout>" #f 0 0 (make-bytevector 1024 0) 0))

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
  (let ((fd (sys-open filename 0 0))) ;; O_RDONLY = 0
    (if (< fd 0)
        #f
        (make-port fd #t #f filename (make-bytevector 1024 0) 0 0 #f 0))))

(define (open-output-file filename)
  (let ((fd (sys-open filename 577 438))) ;; O_WRONLY | O_CREAT | O_TRUNC = 577, 0666 = 438
    (if (< fd 0)
        #f
        (make-port fd #f #f filename #f 0 0 (make-bytevector 1024 0) 0))))

(define (close-port p)
  (if (port? p)
      (if (not (port-is-closed? p))
          (begin
            (if (not (port-is-input? p))
                (flush-output-port p)
                (void))
            (sys-close (port-fd p))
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
  (let ((p (if (null? opt-port) (current-input-port) (car opt-port))))
    (if (and (port? p) (port-is-input? p))
        (if (port-is-closed? p)
            (%eof-object) ;; EOF if closed
            (let ((pos (port-read-pos p))
                  (limit (port-read-limit p))
                  (buf (port-read-buffer p)))
              (if (= pos limit)
                  ;; Buffer empty, refill
                  (let ((n (sys-read (port-fd p) buf 0 1024)))
                    (if (<= n 0)
                        (%eof-object) ;; EOF
                        (begin
                          (set-port-read-limit! p n)
                          (set-port-read-pos! p 1)
                          (bytevector-u8-ref buf 0))))
                  ;; Read from buffer
                  (begin
                    (set-port-read-pos! p (+ pos 1))
                    (bytevector-u8-ref buf pos)))))
        (error 'read-char_expects_input_port p))))

;; Buffered Flush Output
(define (flush-output-port p)
  (let ((pos (port-write-pos p))
        (buf (port-write-buffer p))
        (fd (port-fd p)))
    (if (> pos 0)
        (begin
          (sys-write fd buf 0 pos)
          (set-port-write-pos! p 0)
          (void))
        (void))))

;; Buffered Write Character
(define (write-char code . opt-port)
  (let ((p (if (null? opt-port) (current-output-port) (car opt-port))))
    (if (and (port? p) (not (port-is-input? p)))
        (if (port-is-closed? p)
            (error 'write-char_port_is_closed p)
            (let ((pos (port-write-pos p))
                  (buf (port-write-buffer p)))
              (if buf
                  (begin
                    (bytevector-u8-set! buf pos code)
                    (let ((new-pos (+ pos 1)))
                      (if (= new-pos 1024)
                          (begin
                            (sys-write (port-fd p) buf 0 1024)
                            (set-port-write-pos! p 0)
                            (void))
                          (begin
                            (set-port-write-pos! p new-pos)
                            (void)))))
                  (let ((single-buf (make-bytevector 1 0)))
                    (bytevector-u8-set! single-buf 0 code)
                    (sys-write (port-fd p) single-buf 0 1)
                    (void)))))
        (error 'write-char_expects_output_port p))))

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
                  (fd (port-fd port)))
              (if buf
                  ;; Buffered write
                  (letrec ((loop (lambda (i pos)
                                   (if (< i end)
                                       (let ((code (string-ref-int str i)))
                                         (bytevector-u8-set! buf pos code)
                                         (let ((new-pos (+ pos 1)))
                                           (if (= new-pos 1024)
                                               (begin
                                                 (sys-write fd buf 0 1024)
                                                 (loop (+ i 1) 0))
                                               (loop (+ i 1) new-pos))))
                                       (begin
                                         (set-port-write-pos! port pos)
                                         (void))))))
                    (loop start (port-write-pos port)))
                  ;; Unbuffered write
                  (letrec ((loop (lambda (i)
                                   (if (< i end)
                                       (let ((single-buf (make-bytevector 1 0)))
                                         (bytevector-u8-set! single-buf 0 (string-ref-int str i))
                                         (sys-write fd single-buf 0 1)
                                         (loop (+ i 1)))
                                       (void)))))
                    (loop start)))))
        (error 'write-string_expects_output_port port))))


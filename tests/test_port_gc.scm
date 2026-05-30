(import (scheme base))

(define (test-ports)
  (display "1. Opening output file...\n")
  (let ((out (open-output-file "build/gc_port_tmp.txt")))
    (if (port? out)
        (begin
          (display "  Port created successfully. Writing characters...\n")
          (write-char 72 out)  ; 'H'
          (write-char 101 out) ; 'e'
          (write-char 108 out) ; 'l'
          (write-char 108 out) ; 'l'
          (write-char 111 out) ; 'o'
          (close-port out)
          (display "  Closed output port.\n"))
        (display "  ERROR: Failed to open output file!\n")))

  (display "2. Opening input file...\n")
  (let ((in (open-input-file "build/gc_port_tmp.txt")))
    (if (port? in)
        (begin
          (display "  Port created successfully. Reading first char...\n")
          (let ((c1 (read-char in)))
            (display "  Read: ") (display (integer->char c1)) (newline)
            
            (display "  Triggering garbage collection...\n")
            (collect-garbage)
            
            (display "  Reading second char post-GC...\n")
            (let ((c2 (read-char in)))
              (display "  Read: ") (display (integer->char c2)) (newline)
              
              (display "  Triggering second major garbage collection...\n")
              (collect-garbage)
              
              (display "  Reading remaining chars...\n")
              (let ((c3 (read-char in))
                    (c4 (read-char in))
                    (c5 (read-char in))
                    (c6 (read-char in)))
                (display "  Read remaining: ")
                (display (integer->char c3)) (display (integer->char c4)) (display (integer->char c5)) (newline)
                (display "  EOF test: ") (display (eof-object? c6)) (newline)
                (close-port in)
                (display "Test completed successfully!\n")))))
        (display "  ERROR: Failed to open input file!\n"))))

(test-ports)

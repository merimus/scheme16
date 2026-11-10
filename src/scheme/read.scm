;; Scheme16 Native Reader Implementation
;; Refactored using integer char codes to prevent compiler parser issues with character literals.

(define (make-peekable-port port)
  (if (and (vector? port) (> (vector-length port) 0) (eq? (vector-ref port 0) 'peekable-port))
      port
      (vector 'peekable-port
              port
              (cons #f '())      ; peek cell: (cached-char)
              (cons 1 '())       ; line cell: (current-line)
              (cons 1 '()))))    ; col cell: (current-col)

(define (peekable-port-peek p-port)
  (let ((cell (vector-ref p-port 2)))
    (if (car cell)
        (car cell)
        (let ((c (read-char (vector-ref p-port 1))))
          (set-car! cell c)
          c))))

(define (peekable-port-read p-port)
  (let* ((cell (vector-ref p-port 2))
         (c (if (car cell)
                (let ((cached (car cell)))
                  (set-car! cell #f)
                  cached)
                (read-char (vector-ref p-port 1)))))
    (if (not (eof-object? c))
        (let ((line-cell (vector-ref p-port 3))
              (col-cell (vector-ref p-port 4)))
          (if (= (char->integer c) 10)
              (begin
                (set-car! line-cell (+ (car line-cell) 1))
                (set-car! col-cell 1))
              (set-car! col-cell (+ (car col-cell) 1)))))
    c))

(define (peekable-port-line p-port)
  (car (vector-ref p-port 3)))

(define (peekable-port-col p-port)
  (car (vector-ref p-port 4)))


;; Character Classifications using exact integer ASCII values
(define (my-char-whitespace? c)
  (let ((val (char->integer c)))
    (or (= val 32)   ; space
        (= val 9)    ; tab
        (= val 10)   ; newline
        (= val 13)))) ; return

(define (my-char-numeric? c)
  (let ((val (char->integer c)))
    (and (>= val 48) (<= val 57))))

(define (my-char-delimiter? c)
  (if (eof-object? c)
      #t
      (let ((val (char->integer c)))
        (or (= val 32)   ; space
            (= val 9)    ; tab
            (= val 10)   ; newline
            (= val 13)   ; return
            (= val 40)   ; (
            (= val 41)   ; )
            (= val 91)   ; [
            (= val 93)   ; ]
            (= val 34)   ; "
            (= val 59)   ; ;
            (= val 39)   ; '
            (= val 96)   ; `
            (= val 44))))) ; ,

;; Whitespace and Comment Skippers
(define (skip-whitespace-and-comments p-port)
  (let ((c (peekable-port-peek p-port)))
    (cond
      ((eof-object? c) #f)
      ((my-char-whitespace? c)
       (peekable-port-read p-port)
       (skip-whitespace-and-comments p-port))
      ((= (char->integer c) 59) ; ';'
       (peekable-port-read p-port)
       (letrec ((skip-line (lambda ()
                             (let ((next-c (peekable-port-peek p-port)))
                               (cond
                                 ((eof-object? next-c) #f)
                                 ((= (char->integer next-c) 10) ; newline
                                  (peekable-port-read p-port)
                                  (skip-whitespace-and-comments p-port))
                                 (else
                                  (peekable-port-read p-port)
                                  (skip-line)))))))
         (skip-line)))
      (else #f))))

;; Accumulate raw token buffer up to delimiter
(define (read-token-string p-port)
  (letrec ((loop (lambda (acc)
                   (let ((c (peekable-port-peek p-port)))
                     (if (my-char-delimiter? c)
                         (list->string (reverse acc))
                         (let ((read-c (peekable-port-read p-port)))
                           (loop (cons read-c acc))))))))
    (loop '())))

;; Boolean & Radix Literal Parsers
(define (parse-radix-integer str)
  (let ((len (string-length str)))
    (if (< len 3)
        #f
        (let ((r-char (char->integer (string-ref str 1))))
          (let ((radix (cond
                         ((or (= r-char 120) (= r-char 88)) 16) ; 'x' or 'X'
                         ((or (= r-char 98) (= r-char 66)) 2)   ; 'b' or 'B'
                         ((or (= r-char 111) (= r-char 79)) 8)  ; 'o' or 'O'
                         ((or (= r-char 100) (= r-char 68)) 10) ; 'd' or 'D'
                         (else #f))))
            (if (not radix)
                #f
                (letrec ((loop (lambda (i acc sign)
                                 (if (= i len)
                                     (* acc sign)
                                     (let ((val (char->integer (string-ref str i))))
                                       (cond
                                         ((and (= i 2) (= val 45)) ; '-'
                                          (loop 3 0 -1))
                                         ((and (= i 2) (= val 43)) ; '+'
                                          (loop 3 0 1))
                                         (else
                                          (let ((d (cond
                                                     ((and (>= val 48) (<= val 57)) (- val 48))
                                                     ((and (>= val 97) (<= val 102)) (+ (- val 97) 10))
                                                     ((and (>= val 65) (<= val 70)) (+ (- val 65) 10))
                                                     (else -1))))
                                            (if (and (>= d 0) (< d radix))
                                                (loop (+ i 1) (+ (* acc radix) d) sign)
                                                #f)))))))))
                  (loop 2 0 1))))))))

(define (parse-boolean str)
  (cond
    ((or (string=? str "#t") (string=? str "#true")) #t)
    ((or (string=? str "#f") (string=? str "#false")) #f)
    (else
     (let ((rad-val (parse-radix-integer str)))
       (if rad-val
           rad-val
           #f)))))

;; Numeric helper: Digit char to int
(define (digit-char->integer c)
  (- (char->integer c) 48))

;; Exact Integer Parser
(define (parse-exact-integer str)
  (let ((len (string-length str)))
    (if (= len 0)
        #f
        (letrec ((loop (lambda (i acc sign)
                         (if (= i len)
                             (* acc sign)
                             (let ((c (string-ref str i)))
                               (let ((val (char->integer c)))
                                 (cond
                                   ((and (= i 0) (= val 45)) ; '-'
                                    (loop 1 0 -1))
                                   ((and (= i 0) (= val 43)) ; '+'
                                    (loop 1 0 1))
                                   ((my-char-numeric? c)
                                    (loop (+ i 1) (+ (* acc 10) (digit-char->integer c)) sign))
                                   (else #f))))))))
          (loop 0 0 1)))))

(define (parse-inexact-flonum-find-e str i len)
  (cond
    ((= i len) #f)
    ((let ((val (char->integer (string-ref str i))))
       (or (= val 101) (= val 69))) ; 'e' or 'E'
     i)
    (else (parse-inexact-flonum-find-e str (+ i 1) len))))

(define (parse-inexact-flonum-find-dot mantissa-str i m-len)
  (cond
    ((= i m-len) #f)
    ((= (char->integer (string-ref mantissa-str i)) 46) i) ; '.'
    (else (parse-inexact-flonum-find-dot mantissa-str (+ i 1) m-len))))

(define (parse-inexact-flonum-parse-frac frac-part i acc divisor frac-len)
  (if (= i frac-len)
      acc
      (let ((c (string-ref frac-part i)))
        (if (my-char-numeric? c)
            (let ((digit-val (integer->flonum (digit-char->integer c))))
              (parse-inexact-flonum-parse-frac frac-part
                                               (+ i 1)
                                               (fl+ acc (fl/ digit-val divisor))
                                               (fl* divisor 10.0)
                                               frac-len))
            #f))))

(define (parse-inexact-flonum-pow10 e acc)
  (cond
    ((= e 0) acc)
    ((> e 0) (parse-inexact-flonum-pow10 (- e 1) (fl* acc 10.0)))
    (else (parse-inexact-flonum-pow10 (+ e 1) (fl/ acc 10.0)))))

;; Inexact Flonum Parser
(define (parse-inexact-flonum str)
  (cond
    ((or (string=? str "+inf.0") (string=? str "inf.0"))
     (fl/ (integer->flonum 1) (integer->flonum 0)))
    ((string=? str "-inf.0")
     (fl/ (integer->flonum -1) (integer->flonum 0)))
    ((or (string=? str "+nan.0") (string=? str "-nan.0") (string=? str "nan.0"))
     (fl/ (integer->flonum 0) (integer->flonum 0)))
    (else
     (let ((len (string-length str)))
       (let ((e-idx (parse-inexact-flonum-find-e str 0 len)))
         (let ((mantissa-str (if e-idx (substring str 0 e-idx) str))
               (exponent-str (if e-idx (substring str (+ e-idx 1) len) "")))
           (let ((exp-val (if (string=? exponent-str "")
                              0
                              (parse-exact-integer exponent-str))))
             (if (not exp-val)
                 #f
                 (let ((m-len (string-length mantissa-str)))
                   (let ((dot-idx (parse-inexact-flonum-find-dot mantissa-str 0 m-len)))
                     (let ((int-part (if dot-idx (substring mantissa-str 0 dot-idx) mantissa-str))
                           (frac-part (if dot-idx (substring mantissa-str (+ dot-idx 1) m-len) "")))
                       (let ((sign (if (and (> (string-length int-part) 0)
                                            (= (char->integer (string-ref int-part 0)) 45)) ; '-'
                                       -1
                                       1)))
                         (let ((abs-int-str (if (and (> (string-length int-part) 0)
                                                     (let ((v (char->integer (string-ref int-part 0))))
                                                       (or (= v 43) (= v 45)))) ; '+' or '-'
                                                (substring int-part 1 (string-length int-part))
                                                int-part)))
                           (let ((int-val (if (string=? abs-int-str "")
                                              0
                                              (parse-exact-integer abs-int-str))))
                             (if (not int-val)
                                 #f
                                 (let ((frac-val (parse-inexact-flonum-parse-frac frac-part 0 0.0 10.0 (string-length frac-part))))
                                   (if (not frac-val)
                                       #f
                                       (let ((mantissa-val (fl* (integer->flonum sign)
                                                                (fl+ (integer->flonum int-val) frac-val))))
                                         (fl* mantissa-val (parse-inexact-flonum-pow10 exp-val 1.0))))))))))))))))))))

(define (parse-real-number str)
  (let ((exact-val (parse-exact-integer str)))
    (if exact-val
        exact-val
        (parse-inexact-flonum str))))

(define (find-complex-split-idx stem)
  (let ((len (string-length stem)))
    (let loop ((i 1))
      (if (>= i len)
          #f
          (let ((v (char->integer (string-ref stem i))))
            (if (or (= v 43) (= v 45)) ; "+" or "-"
                (let ((prev-v (char->integer (string-ref stem (- i 1)))))
                  (if (or (= prev-v 101) (= prev-v 69)) ; "e" or "E"
                      (loop (+ i 1))
                      i))
                (loop (+ i 1))))))))

(define (parse-complex-number str)
  (let ((len (string-length str)))
    (if (< len 2)
        #f
        (let ((last-v (char->integer (string-ref str (- len 1)))))
          (if (or (= last-v 105) (= last-v 73)) ; "i" or "I"
              (let ((stem (substring str 0 (- len 1))))
                (let ((split-idx (find-complex-split-idx stem)))
                  (if split-idx
                      (let ((real-str (substring stem 0 split-idx))
                            (imag-str (substring stem split-idx (string-length stem))))
                        (let ((r-val (parse-real-number real-str))
                              (i-val (cond
                                       ((string=? imag-str "+") 1)
                                       ((string=? imag-str "-") -1)
                                       (else (parse-real-number imag-str)))))
                          (if (and r-val i-val)
                              (make-rectangular r-val i-val)
                              #f)))
                      (let ((i-val (cond
                                     ((string=? stem "") 1)
                                     ((string=? stem "+") 1)
                                     ((string=? stem "-") -1)
                                     (else (parse-real-number stem)))))
                        (if i-val
                            (make-rectangular 0 i-val)
                            #f)))))
              #f)))))

;; Atomic Token Parser Dispatcher
(define (parse-token str)
  (let ((len (string-length str)))
    (if (= len 0)
        #f
        (let ((first-c (string-ref str 0)))
          (let ((first-val (char->integer first-c)))
            (cond
              ((and (> len 1) (= first-val 35) (= (char->integer (string-ref str 1)) 92)) ; #\
               (parse-character-literal str))
              ((= first-val 35) ; #
               (parse-boolean str))
              ((or (my-char-numeric? first-c)
                   (and (> len 1)
                        (or (= first-val 43) (= first-val 45)) ; + or -
                        (or (my-char-numeric? (string-ref str 1))
                            (= (char->integer (string-ref str 1)) 46))) ; .
                   (= first-val 46)) ; .
               (let ((exact-val (parse-exact-integer str)))
                 (if exact-val
                     exact-val
                     (let ((fl-val (parse-inexact-flonum str)))
                       (if fl-val
                           fl-val
                           (let ((cx-val (parse-complex-number str)))
                             (if cx-val
                                 cx-val
                                 (string->symbol str))))))))
              ((or (string=? str "+inf.0") (string=? str "-inf.0") (string=? str "+nan.0") (string=? str "-nan.0") (string=? str "nan.0"))
               (parse-inexact-flonum str))
              (else
               (let ((cx-val (parse-complex-number str)))
                 (if cx-val
                     cx-val
                     (string->symbol str))))))))))

;; Character Literal Parser
(define (parse-character-literal str)
  (let ((len (string-length str)))
    (if (<= len 2)
        (error "invalid character literal" str)
        (if (= len 3)
            (string-ref str 2)
            (let ((name (substring str 2 len)))
              (cond
                ((string=? name "space") (integer->char 32))
                ((string=? name "newline") (integer->char 10))
                ((string=? name "tab") (integer->char 9))
                ((string=? name "return") (integer->char 13))
                (else (error "unknown character name" name))))))))

;; String Literal Parser
(define (read-string-literal p-port)
  (letrec ((loop (lambda (acc)
                   (let ((c (peekable-port-read p-port)))
                     (cond
                       ((eof-object? c)
                        (error "EOF inside a string literal"))
                       ((= (char->integer c) 34) ; '"'
                        (list->string (reverse acc)))
                       ((= (char->integer c) 92) ; '\\'
                        (let ((next-c (peekable-port-read p-port)))
                          (cond
                            ((eof-object? next-c)
                             (error "EOF after backslash in string literal"))
                            ((= (char->integer next-c) 110) ; 'n'
                             (loop (cons (integer->char 10) acc)))
                            ((= (char->integer next-c) 116) ; 't'
                             (loop (cons (integer->char 9) acc)))
                            ((= (char->integer next-c) 114) ; 'r'
                             (loop (cons (integer->char 13) acc)))
                            ((= (char->integer next-c) 34) ; '"'
                             (loop (cons (integer->char 34) acc)))
                            ((= (char->integer next-c) 92) ; '\\'
                             (loop (cons (integer->char 92) acc)))
                            (else
                             (loop (cons next-c acc))))))
                       (else
                        (loop (cons c acc))))))))
    (loop '())))

;; Recursive List Literal Parser
(define (read-error-loc p-port opt-line opt-col)
  (let ((file (or (get-current-read-filename) "<input>"))
        (line (or opt-line (peekable-port-line p-port)))
        (col (or opt-col (peekable-port-col p-port))))
    (string-append file ":" (number->string line) ":" (number->string col))))

(define (read-list-literal p-port open-char)
  (let ((close-char (if (= open-char 40) 41 93))
        (start-line (peekable-port-line p-port))
        (start-col (peekable-port-col p-port))
        (file (get-current-read-filename)))
    (letrec ((loop (lambda ()
                     (skip-whitespace-and-comments p-port)
                     (let ((c (peekable-port-peek p-port)))
                       (cond
                         ((eof-object? c)
                          (error (string-append (or file "<input>") ":" (number->string start-line) ":" (number->string start-col) ": EOF inside a list")))
                         ((= (char->integer c) close-char)
                          (peekable-port-read p-port) ; consume close parenthesis
                          '())
                         ((= (char->integer c) 46) ; '.'
                          (let ((tok-str (read-token-string p-port)))
                            (if (string=? tok-str ".")
                                (let ((cdr-val (parse-datum-port p-port)))
                                  (skip-whitespace-and-comments p-port)
                                  (let ((next-c (peekable-port-peek p-port)))
                                    (if (and (not (eof-object? next-c)) (= (char->integer next-c) close-char))
                                        (begin
                                          (peekable-port-read p-port) ; consume close parenthesis
                                          cdr-val)
                                        (error "Invalid dotted list format"))))
                                (let ((car-val (parse-token tok-str)))
                                  (cons car-val (loop))))))
                         (else
                          (let ((car-val (parse-datum-port p-port)))
                            (cons car-val (loop)))))))))
      (let ((res (loop)))
        (if (and (pair? res) file)
            (record-source-loc! res (string-append file ":" (number->string start-line) ":" (number->string start-col))))
        res))))

;; Validate Byte list values in [0, 255]
(define (validate-byte-list lst)
  (letrec ((loop (lambda (curr)
                   (if (null? curr)
                       #t
                       (let ((x (car curr)))
                         (if (and (integer? x) (>= x 0) (<= x 255))
                             (loop (cdr curr))
                             (error "Bytevector elements must be exact integers in [0, 255]" x)))))))
    (loop lst)))

;; List-to-Bytevector Conversion
(define (list->bytevector lst)
  (let* ((len (length lst))
         (bv (make-bytevector len 0)))
    (letrec ((loop (lambda (i curr)
                     (if (null? curr)
                         bv
                         (begin
                           (bytevector-u8-set! bv i (car curr))
                           (loop (+ i 1) (cdr curr)))))))
      (loop 0 lst))))

;; Base S-expression parser entry point
(define (parse-datum-port p-port)
  (skip-whitespace-and-comments p-port)
  (let ((c (peekable-port-peek p-port)))
    (cond
      ((eof-object? c) c)
      ((= (char->integer c) 34) ; '"'
       (peekable-port-read p-port)
       (read-string-literal p-port))
      ((or (= (char->integer c) 40) (= (char->integer c) 91)) ; '(' or '['
       (peekable-port-read p-port)
       (read-list-literal p-port (char->integer c)))
      ((or (= (char->integer c) 41) (= (char->integer c) 93)) ; ')' or ']'
       (peekable-port-read p-port)
       (error (string-append (read-error-loc p-port #f #f) ": unexpected closing delimiter") c))
      ((= (char->integer c) 39) ; '\'' (quote)
       (peekable-port-read p-port)
       (list 'quote (parse-datum-port p-port)))
      ((= (char->integer c) 96) ; '`' (quasiquote)
       (peekable-port-read p-port)
       (list 'quasiquote (parse-datum-port p-port)))
      ((= (char->integer c) 44) ; ',' (unquote or unquote-splicing)
       (peekable-port-read p-port)
       (let ((next-c (peekable-port-peek p-port)))
         (if (and (not (eof-object? next-c)) (= (char->integer next-c) 64)) ; '@'
             (begin
               (peekable-port-read p-port) ; consume '@'
               (list 'unquote-splicing (parse-datum-port p-port)))
             (list 'unquote (parse-datum-port p-port)))))
      ((= (char->integer c) 35) ; '#'
       (peekable-port-read p-port) ; consume '#'
       (let ((next-c (peekable-port-peek p-port)))
         (cond
            ((eof-object? next-c)
             (error "EOF after '#'"))
            ((= (char->integer next-c) 92) ; '\\'
             (peekable-port-read p-port) ; consume '\\'
             (let ((c2 (peekable-port-peek p-port)))
               (if (eof-object? c2)
                   (error "EOF after '#\\'")
                   (if (my-char-delimiter? c2)
                       (peekable-port-read p-port) ; consume the delimiter character itself
                       (let ((tok (read-token-string p-port)))
                         (cond
                           ((string=? tok "space") (integer->char 32))
                           ((string=? tok "newline") (integer->char 10))
                           ((string=? tok "tab") (integer->char 9))
                           ((string=? tok "return") (integer->char 13))
                           ((= (string-length tok) 1) (string-ref tok 0))
                           (else (error "unknown character name" tok))))))))
            ((= (char->integer next-c) 40) ; '('
             (peekable-port-read p-port) ; consume '('
             (let ((lst (read-list-literal p-port 40)))
                (list->vector lst)))
           ((= (char->integer next-c) 117) ; 'u'
            (peekable-port-read p-port) ; consume 'u'
            (let ((next-c2 (peekable-port-peek p-port)))
              (if (and (not (eof-object? next-c2)) (= (char->integer next-c2) 56)) ; '8'
                  (begin
                    (peekable-port-read p-port) ; consume '8'
                    (let ((next-c3 (peekable-port-peek p-port)))
                      (if (and (not (eof-object? next-c3)) (= (char->integer next-c3) 40)) ; '('
                          (begin
                            (peekable-port-read p-port) ; consume '('
                            (let ((lst (read-list-literal p-port 40)))
                              (validate-byte-list lst)
                              (list->bytevector lst)))
                          (error "Invalid bytevector prefix format"))))
                  (error "Invalid bytevector prefix format"))))
           (else
            (let ((tok-str (read-token-string p-port)))
              (parse-token (string-append "#" tok-str)))))))
      (else
       (let ((tok-str (read-token-string p-port)))
         (if (string=? tok-str "")
             (let ((bad-c (peekable-port-read p-port)))
               (error "unexpected character" bad-c))
             (parse-token tok-str)))))))

;; Unified R7RS read wrapper
(define (read . opt-port)
  (let ((port (if (null? opt-port) (current-input-port) (car opt-port))))
    (let ((p-port (make-peekable-port port)))
      (parse-datum-port p-port))))

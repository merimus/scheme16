(define-library (scheme16 compat)
  (export string-ref-int code->string read-file gensym flonum? flonum->string flonum->integer
          %and %or %xor %not %ashift %bytevector-slice->string %symbol-hash
          get-symbol-lineage register-symbol-lineage!
          fl+ fl- fl* fl/ fl= fl< fl> fl<= fl>=)
  (import (scheme base)
          (scheme file)
          (scheme read))
  (cond-expand
    (gauche
     (import (gauche base))
     (begin
       (define (%and a b) (logand a b))
       (define (%or a b) (logior a b))
       (define (%xor a b) (logxor a b))
       (define (%not a) (lognot a))
       (define (%ashift a b) (ash a b))
       (define (%symbol-hash sym) (symbol-hash sym))
       (define (flonum->integer x) (exact (truncate x))))))
  (begin
    (define symbol-lineage-alist (cons '() '()))

    (define (register-symbol-lineage! sym orig-name)
      (set-car! symbol-lineage-alist (cons (cons sym orig-name) (car symbol-lineage-alist))))

    (define (get-symbol-lineage sym)
      (let ((pair (assq sym (car symbol-lineage-alist))))
        (if pair (cdr pair) (symbol->string sym))))

    (define (fl+ a b) (+ a b))
    (define (fl- a b) (- a b))
    (define (fl* a b) (* a b))
    (define (fl/ a b) (/ a b))
    (define (fl= a b) (= a b))
    (define (fl< a b) (< a b))
    (define (fl> a b) (> a b))
    (define (fl<= a b) (<= a b))
    (define (fl>= a b) (>= a b))
    (define (flonum? x)
      (and (number? x) (not (exact? x))))
    (define (flonum->string x)
      (number->string x))
    (define (string-ref-int str idx)
      (char->integer (string-ref str idx)))
    (define (code->string code)
      (string (integer->char code)))
    (define (read-file filepath)
      (with-input-from-file filepath
        (lambda ()
          (letrec ((loop (lambda ()
                           (let ((datum (read)))
                             (if (eof-object? datum)
                                 '()
                                 (cons datum (loop)))))))
            (loop)))))

    (define gensym-counter (cons 0 '()))
    (define (gensym . opt-prefix)
      (let* ((c (car gensym-counter))
             (_ (set-car! gensym-counter (+ c 1)))
             (sym (string->symbol (string-append "g16_" (number->string c)))))
        (if (not (null? opt-prefix))
            (register-symbol-lineage! sym (car opt-prefix))
            #f)
        sym))

    (define (%bytevector-slice->string bv start end)
      (letrec ((loop (lambda (s e)
                       (let ((len (- e s)))
                         (cond
                           ((<= len 0) "")
                           ((= len 1) (code->string (bytevector-u8-ref bv s)))
                           (else
                            (let ((mid (+ s (quotient len 2))))
                              (string-append (loop s mid) (loop mid e)))))))))
        (loop start end)))))

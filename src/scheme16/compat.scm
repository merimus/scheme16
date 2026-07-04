(define-library (scheme16 compat)
  (export string-ref-int code->string read-file gensym flonum? flonum->string flonum->integer
          %and %or %xor %not %ashift %bytevector-slice->string)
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
       (define (flonum->integer x) (exact (truncate x))))))
  (begin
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
    (define (gensym)
      (let ((c (car gensym-counter)))
        (set-car! gensym-counter (+ c 1))
        (string->symbol (string-append "g16_" (number->string c)))))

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

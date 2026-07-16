;;; Scheme16 FASL (Fast Loading AST/Binary Object Format) Serializer & Reader
(define-library (scheme16 fasl)
  (export write-fasl
          read-fasl
          make-fasl-payload
          fasl-payload?
          fasl-payload-library-name
          fasl-payload-exports
          fasl-payload-macro-env
          fasl-payload-ast)
  (import (scheme base)
          (scheme cxr)
          (scheme file)
          (scheme read)
          (scheme write))
  (begin
    (define (make-fasl-payload lib-name exports macro-env ast)
      (list 'scheme16-fasl-v1 lib-name exports macro-env ast))

    (define (fasl-payload? obj)
      (and (pair? obj) (eq? (car obj) 'scheme16-fasl-v1)))

    (define (fasl-payload-library-name obj) (cadr obj))
    (define (fasl-payload-exports obj) (caddr obj))
    (define (fasl-payload-macro-env obj) (cadddr obj))
    (define (fasl-payload-ast obj) (list-ref obj 4))

    (define (write-fasl lib-name exports macro-env ast path)
      (let ((port (open-output-file path)))
        (write (make-fasl-payload lib-name exports macro-env ast) port)
        (newline port)
        (close-port port)))

    (define (read-fasl path)
      (let* ((port (open-input-file path))
             (payload (read port)))
        (close-port port)
        (if (fasl-payload? payload)
            payload
            (error "read-fasl: Invalid FASL payload format" payload))))
  ))

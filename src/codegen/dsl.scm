(define-library (codegen dsl)
  (export emit-insn
          emit-instructions
          peephole-optimize
          peephole-optimize-fixed-point
          emit-boolean-convert
          emit-boolean-convert-from-al
          emit-closure-call)
  (import (scheme base) (scheme write) (scheme cxr))
  (begin
    (define (emit-operand op port)
      (cond
        ((symbol? op)
         (display op port))
        ((string? op)
         (display op port))
        ((integer? op)
         (display op port))
        ((and (list? op) (not (null? op)))
         (cond
           ((eq? (car op) 'imm)
            (display "$" port)
            (display (cadr op) port))
           ((eq? (car op) 'offset)
            (display (cadr op) port)
            (display "(" port)
            (display (caddr op) port)
            (if (not (null? (cdddr op)))
                (begin
                  (display "," port)
                  (display (car (cdddr op)) port)
                  (if (not (null? (cdr (cdddr op))))
                      (begin
                        (display "," port)
                        (display (cadr (cdddr op)) port))
                      #f))
                #f)
            (display ")" port))
           (else
            (error "Unknown operand list structure" op))))
        (else
         (error "Invalid operand type" op))))

    (define (emit-insn insn port)
      (cond
        ((eq? (car insn) 'label)
         (display (cadr insn) port)
         (display ":\n" port))
        ((eq? (car insn) 'raw)
         (display (cadr insn) port))
        ((eq? (car insn) 'comment)
         (display "    # " port)
         (display (cadr insn) port)
         (display "\n" port))
        (else
         (display "    " port)
         (display (car insn) port)
         (let ((operands (cdr insn)))
           (if (not (null? operands))
               (begin
                 (display " " port)
                 (emit-operand (car operands) port)
                 (let loop ((rem (cdr operands)))
                   (if (not (null? rem))
                       (begin
                         (display ", " port)
                         (emit-operand (car rem) port)
                         (loop (cdr rem)))
                       #f)))
               #f))
         (display "\n" port))))

    (define (emit-instructions insns port)
      (let loop ((rem insns))
        (if (not (null? rem))
            (begin
              (emit-insn (car rem) port)
              (loop (cdr rem)))
            #f)))

    (define (depends-on? operand reg)
      (cond
        ((eq? operand reg) #t)
        ((and (list? operand) (not (null? operand)))
         (cond
           ((eq? (car operand) 'offset)
            (or (eq? (caddr operand) reg)
                (depends-on? (cadr operand) reg)))
           ((eq? (car operand) 'imm)
            (depends-on? (cadr operand) reg))
           (else #f)))
        (else #f)))

    (define (peephole-optimize insns)
      (let loop ((in insns) (out '()))
        (cond
          ((null? in)
           (reverse out))
          
          ;; Pattern 1: (pushq <src>) directly followed by (popq <dest>)
          ((and (not (null? (cdr in)))
                (eq? (car (car in)) 'pushq)
                (eq? (car (cadr in)) 'popq))
           (let ((src (cadr (car in)))
                 (dest (cadr (cadr in))))
             (if (eq? src dest)
                 (loop (cddr in) out)
                 (loop (cddr in) (cons (list 'movq src dest) out)))))
                 
          ;; Pattern 2: (movq <src> <dest>) where <src> and <dest> are the same
          ((and (eq? (car (car in)) 'movq)
                (not (null? (cdr (car in))))
                (not (null? (cddr (car in))))
                (eq? (cadr (car in)) (caddr (car in))))
           (loop (cdr in) out))

          ;; Pattern 3: (pushq %rax) followed by (movq <operand> %rax) followed by (popq %rbx)
          ;; Can be optimized to: (movq %rax %rbx) followed by (movq <operand> %rax)
          ;; Provided <operand> does not contain %rbx or %rsp.
          ((and (not (null? (cdr in)))
                (not (null? (cddr in)))
                (eq? (car (car in)) 'pushq)
                (eq? (car (cadr in)) 'movq)
                (let ((snd (cadr in)))
                  (and (not (null? (cdr snd)))
                       (not (null? (cddr snd)))))
                (eq? (caddr (cadr in)) '%rax)
                (eq? (car (caddr in)) 'popq))
           (let ((push-src (cadr (car in)))
                 (mov-src (cadr (cadr in)))
                 (pop-dest (cadr (caddr in))))
             (if (and (not (depends-on? mov-src pop-dest))
                      (not (depends-on? mov-src '%rsp)))
                 (loop (cdddr in) (cons (list 'movq mov-src '%rax) (cons (list 'movq push-src pop-dest) out)))
                 (loop (cdr in) (cons (car in) out)))))
           
          ;; Otherwise, pass through
          (else
           (loop (cdr in) (cons (car in) out))))))

    (define (peephole-optimize-fixed-point insns)
      (let ((opt (peephole-optimize insns)))
        (if (equal? opt insns)
            opt
            (peephole-optimize-fixed-point opt))))

    (define (emit-boolean-convert-from-al port)
      (emit-instructions '((movzbq %al %rax)
                           (shlq (imm 6) %rax)
                           (addq (imm 47) %rax))
                         port))

    (define (emit-boolean-convert port)
      (emit-instructions '((sete %al)
                           (movzbq %al %rax)
                           (shlq (imm 6) %rax)
                           (addq (imm 47) %rax))
                         port))

    (define (emit-closure-call num-args port)
      (emit-instructions (list (list 'movq (list 'imm (* num-args 8)) '%rax)
                               '(raw "    call *-1(%r10)\n"))
                         port))
  ))

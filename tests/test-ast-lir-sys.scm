(import (scheme base)
        (scheme write)
        (codegen ast-lir)
        (codegen context))

(define (test-sys-lir)
  (display "--- Testing Sys/Threading AST -> LIR ---")
  (newline)
  (let* ((ctx (make-codegen-context
               (list '())        ;; lambdas
               (list '())        ;; stackmaps
               (list 20 0 0)     ;; frame-size
               (list '())        ;; closure-metadata
               (list #f)         ;; current-proc
               (lambda (x) 123)  ;; asid-generator
               (list '())        ;; strings-list
               (list '())        ;; flonums-list
               (list '())        ;; symbols-list
               (list '())        ;; globals-list
               (list '())        ;; static-closures-list
               (list '())        ;; allocation-sites
               (list #f)))       ;; parent-cell
         (ast-open '(SysOpen (Var path) (Int 1) (Int 666)))
         (ast-read '(SysRead (Var fd) (Var buf) (Int 100) (Int 0)))
         (ast-write '(SysWrite (Var fd) (Var buf) (Int 100) (Int 0)))
         (ast-close '(SysClose (Var fd)))
         (ast-exit '(SysExit (Int 0)))
         (ast-thread-make '(SysThreadMake (Var thunk)))
         (ast-thread-start '(SysThreadStart (Var t)))
         (ast-thread-yield '(SysThreadYield))
         (ast-thread-join '(SysThreadJoin (Var t)))
         (ast-mutex-make '(SysMutexMake))
         (ast-mutex-lock '(SysMutexLock (Var m)))
         (ast-mutex-unlock '(SysMutexUnlock (Var m)))
         (ast-cond-make '(SysCondvarMake))
         (ast-cond-wait '(SysCondvarWait (Var c) (Var m)))
         (ast-cond-sig '(SysCondvarSignal (Var c)))
         (ast-cond-broad '(SysCondvarBroadcast (Var c)))
         (ast-get-winds '(SysGetActiveWinds))
         (ast-set-winds '(SysSetActiveWinds (Var w))))

    (define (test-ast name ast)
      (display name) (display ": ") (write ast) (newline)
      (let ((lir (ast->lir ast '((path stack -16) (fd stack -24) (buf stack -32) (thunk stack -40) (t stack -48) (m stack -56) (c stack -64) (w stack -72)) -80 ctx)))
        (for-each (lambda (insn) (write insn) (newline)) lir)
        (newline)))

    (test-ast "SysOpen" ast-open)
    (test-ast "SysRead" ast-read)
    (test-ast "SysWrite" ast-write)
    (test-ast "SysClose" ast-close)
    (test-ast "SysExit" ast-exit)
    (test-ast "SysThreadMake" ast-thread-make)
    (test-ast "SysThreadStart" ast-thread-start)
    (test-ast "SysThreadYield" ast-thread-yield)
    (test-ast "SysThreadJoin" ast-thread-join)
    (test-ast "SysMutexMake" ast-mutex-make)
    (test-ast "SysMutexLock" ast-mutex-lock)
    (test-ast "SysMutexUnlock" ast-mutex-unlock)
    (test-ast "SysCondvarMake" ast-cond-make)
    (test-ast "SysCondvarWait" ast-cond-wait)
    (test-ast "SysCondvarSignal" ast-cond-sig)
    (test-ast "SysCondvarBroadcast" ast-cond-broad)
    (test-ast "SysGetActiveWinds" ast-get-winds)
    (test-ast "SysSetActiveWinds" ast-set-winds)
    (display "Sys/Threading LIR Test complete.\n")))

(test-sys-lir)

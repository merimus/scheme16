(library (scheme thread)
  (export
    make-thread thread-start! thread-yield! thread-join!
    make-mutex mutex-lock! mutex-unlock!
    make-condvar condvar-wait! condvar-signal! condvar-broadcast!)
  (import (chezscheme))
  
  (begin
    (define (make-thread thunk)
      (vector 'thread #f thunk))
      
    (define (thread-start! t)
      (let ((thunk (vector-ref t 2)))
        (let ((tid (fork-thread thunk)))
          (vector-set! t 1 tid)
          t)))
          
    (define (thread-yield!)
      #f)
      
    (define (thread-join! t)
      (let ((tid (vector-ref t 1)))
        (if tid
            (thread-join tid)
            #f)))
    (define (mutex-lock! m)
      (mutex-acquire m))
      
    (define (mutex-unlock! m)
      (mutex-release m))
      
    (define (make-condvar)
      (make-condition))
      
    (define (condvar-wait! c m)
      (condition-wait c m))
      
    (define (condvar-signal! c)
      (condition-signal c))
      
    (define (condvar-broadcast! c)
      (condition-broadcast c))
    ))

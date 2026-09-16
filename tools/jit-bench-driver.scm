;;; In-Memory JIT Benchmark Suite Driver (tools/jit-bench-driver.scm)
;;; Sequentially compiles and executes R7RS benchmarks in-memory using `jit-eval`
;;; within a single compiler process, collecting compile times, execution runtimes,
;;; and RSS memory usage into a structured report.

(import (scheme base)
        (scheme cxr)
        (scheme file)
        (scheme read)
        (scheme write)
        (scheme time)
        (scheme inexact)
        (scheme process-context)
        (scheme16 compat)
        (codegen jit))

(define (get-current-rss-kb)
  (%foreign-call "scheme_get_current_rss_kb" '() 'int64))

(define (get-peak-rss-kb)
  (%foreign-call "scheme_get_peak_rss_kb" '() 'int64))

(define (kb->mb-str kb)
  (let* ((tenths (exact (round (/ (* (inexact kb) 10.0) 1024.0))))
         (whole (quotient tenths 10))
         (frac (remainder (abs tenths) 10)))
    (string-append (number->string whole) "." (number->string frac))))

(define (format-secs x)
  (let* ((val (if (< x 0.0) 0.0 (inexact x)))
         (millis (exact (round (* val 1000.0))))
         (whole (quotient millis 1000))
         (rem (remainder millis 1000))
         (rem-str (cond ((< rem 10) (string-append "00" (number->string rem)))
                        ((< rem 100) (string-append "0" (number->string rem)))
                        (else (number->string rem)))))
    (string-append (number->string whole) "." rem-str)))

(define (pad-right str width)
  (let ((len (string-length str)))
    (if (>= len width)
        str
        (string-append str (make-string (- width len) #\space)))))

(define (pad-left str width)
  (let ((len (string-length str)))
    (if (>= len width)
        str
        (string-append (make-string (- width len) #\space) str))))

(define default-benchmarks
  '("fib" "tak" "cpstak" "ack" "sum" "sumfp"
    "diviter" "divrec" "primes" "nqueens"
    "takl" "destruc" "deriv" "triangl" "quicksort"))

(define all-r7rs-benchmarks
  '("browse" "deriv" "destruc" "diviter" "divrec" "puzzle" "triangl" "tak" "takl" "ntakl" "cpstak" "ctak"
    "fib" "fibc" "fibfp" "sum" "sumfp" "fft" "mbrot" "mbrotZ" "nucleic" "pi" "pnpoly" "ray" "simplex"
    "ack" "array1" "string" "sum1" "cat" "tail" "wc" "read1"
    "compiler" "conform" "dynamic" "earley" "graphs" "lattice" "matrix" "maze" "mazefun" "nqueens" "paraffins" "parsing" "peval" "primes" "quicksort" "scheme" "slatex" "chudnovsky"
    "nboyer" "sboyer" "gcbench" "mperm"
    "equal" "bv2string"))

;; Construct the self-contained S-expression program for `jit-eval`
(define (build-jit-benchmark-expr bench-name)
  (let* ((prelude-path "r7rs-benchmarks/src/Scheme16-prelude.scm")
         (src-path (string-append "r7rs-benchmarks/src/" bench-name ".scm"))
         (input-path (string-append "r7rs-benchmarks/inputs/" bench-name ".input"))
         (prelude-forms (read-file prelude-path))
         (bench-forms (read-file src-path))
         (harness-forms
          `((define (hide r x)
              (call-with-values
               (lambda ()
                 (values (vector values (lambda (x) x))
                         (if (< r 100) 0 1)))
               (lambda (v i)
                 ((vector-ref v i) x))))
            (define (run-r7rs-benchmark name count thunk ok?)
              (let* ((j/s (jiffies-per-second))
                     (j0 (current-jiffy)))
                (let loop ((i 0)
                           (result #f))
                  (cond ((< i count)
                         (loop (+ i 1) (thunk)))
                        ((ok? result)
                         (let* ((j1 (current-jiffy))
                                (secs (inexact (/ (- j1 j0) j/s))))
                           (list name count secs #t)))
                        (else
                         (let* ((j1 (current-jiffy))
                                (secs (inexact (/ (- j1 j0) j/s))))
                           (list name count secs #f)))))))
            (with-input-from-file ,input-path
              (lambda ()
                (run-benchmark))))))
    `(begin
       (import (scheme base) (scheme file) (scheme read) (scheme write) (scheme time))
       ,@prelude-forms
       ,@bench-forms
       ,@harness-forms)))

(define (run-single-jit-benchmark bench-name)
  (collect-garbage 'major)
  (let* ((expr (build-jit-benchmark-expr bench-name))
         (j/s (inexact (jiffies-per-second)))
         (j0 (inexact (current-jiffy)))
         (res (jit-eval expr))
         (j1 (inexact (current-jiffy)))
         (total-secs (/ (- j1 j0) j/s))
         (full-name (if (and (pair? res) (string? (car res))) (car res) bench-name))
         (count (if (and (pair? res) (pair? (cdr res))) (cadr res) 0))
         (run-secs (if (and (pair? res) (pair? (cdr res)) (pair? (cddr res)))
                       (inexact (caddr res))
                       0.0))
         (passed? (if (and (pair? res) (pair? (cdr res)) (pair? (cddr res)) (pair? (cdddr res)))
                      (cadddr res)
                      #f))
         (compile-secs (if (> total-secs run-secs) (- total-secs run-secs) 0.001))
         (cur-rss-kb (get-current-rss-kb))
         (peak-rss-kb (get-peak-rss-kb)))
    (list bench-name full-name count compile-secs run-secs total-secs cur-rss-kb peak-rss-kb passed?)))

(define (print-row row)
  (let ((bench-name (list-ref row 0))
        (full-name (list-ref row 1))
        (count (list-ref row 2))
        (compile-secs (list-ref row 3))
        (run-secs (list-ref row 4))
        (total-secs (list-ref row 5))
        (cur-rss-kb (list-ref row 6))
        (peak-rss-kb (list-ref row 7))
        (passed? (list-ref row 8)))
    (display (pad-right bench-name 12))
    (display " | ")
    (display (pad-right full-name 18))
    (display " | ")
    (display (pad-left (string-append (format-secs compile-secs) " s") 10))
    (display " | ")
    (display (pad-left (string-append (format-secs run-secs) " s") 10))
    (display " | ")
    (display (pad-left (string-append (format-secs total-secs) " s") 10))
    (display " | ")
    (display (pad-left (string-append (kb->mb-str cur-rss-kb) " MB") 10))
    (display " | ")
    (display (pad-left (string-append (kb->mb-str peak-rss-kb) " MB") 10))
    (display " | ")
    (display (if passed? "PASS" "FAIL"))
    (newline)
    (flush-output-port (current-output-port))))

(define (write-markdown-report rows report-path total-compile total-run total-wall pass-count total-count)
  (let ((out (open-output-file report-path)))
    (when out
      (display "# Scheme16 In-Memory `jit-eval` Benchmark Suite Report\n\n" out)
      (display "| Benchmark | Workload (`name:input:iters`) | JIT Compile (s) | Kernel Run (s) | Total `jit-eval` (s) | Live RSS (MB) | Peak RSS (MB) | Status |\n" out)
      (display "| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: |\n" out)
      (for-each
       (lambda (row)
         (let ((bench-name (list-ref row 0))
               (full-name (list-ref row 1))
               (compile-secs (list-ref row 3))
               (run-secs (list-ref row 4))
               (total-secs (list-ref row 5))
               (cur-rss-kb (list-ref row 6))
               (peak-rss-kb (list-ref row 7))
               (passed? (list-ref row 8)))
           (display (string-append "| **`" bench-name "`** | `" full-name "` | "
                                   (format-secs compile-secs) " s | "
                                   (format-secs run-secs) " s | "
                                   (format-secs total-secs) " s | "
                                   (kb->mb-str cur-rss-kb) " MB | "
                                   (kb->mb-str peak-rss-kb) " MB | "
                                   (if passed? "PASS" "FAIL") " |\n")
                    out)))
       rows)
      (let ((n (if (> total-count 0) (inexact total-count) 1.0)))
        (display (string-append "| **Total** | **" (number->string pass-count) "/" (number->string total-count) " Passed** | **"
                                (format-secs total-compile) " s** | **"
                                (format-secs total-run) " s** | **"
                                (format-secs total-wall) " s** | — | **"
                                (kb->mb-str (get-peak-rss-kb)) " MB** | **"
                                (if (= pass-count total-count) "ALL PASS" "PARTIAL") "** |\n")
                 out)
        (display (string-append "| **Average** | — | **"
                                (format-secs (/ total-compile n)) " s** | **"
                                (format-secs (/ total-run n)) " s** | **"
                                (format-secs (/ total-wall n)) " s** | — | — | — |\n")
                 out))
      (close-output-port out))))

(define (main)
  (let* ((raw-args (cdr (command-line)))
         (benchmarks (cond ((null? raw-args) default-benchmarks)
                           ((string=? (car raw-args) "--all") all-r7rs-benchmarks)
                           (else raw-args))))
    (display "================================================================================================================\n")
    (display "                     Scheme16 In-Memory JIT (`jit-eval`) Benchmark Suite Runner & Report\n")
    (display "================================================================================================================\n")
    (display (pad-right "Benchmark" 12))
    (display " | ")
    (display (pad-right "Workload" 18))
    (display " | ")
    (display (pad-left "JIT Comp" 10))
    (display " | ")
    (display (pad-left "JIT Run" 10))
    (display " | ")
    (display (pad-left "Total" 10))
    (display " | ")
    (display (pad-left "Live RSS" 10))
    (display " | ")
    (display (pad-left "Peak RSS" 10))
    (display " | Status\n")
    (display "----------------------------------------------------------------------------------------------------------------\n")
    (flush-output-port (current-output-port))

    (let loop ((benches benchmarks)
               (rows '())
               (total-compile 0.0)
               (total-run 0.0)
               (total-wall 0.0)
               (pass-count 0)
               (total-count 0))
      (if (null? benches)
          (let ((ordered-rows (reverse rows))
                (n (if (> total-count 0) (inexact total-count) 1.0)))
            (display "----------------------------------------------------------------------------------------------------------------\n")
            (display (pad-right "TOTAL" 12))
            (display " | ")
            (display (pad-right (string-append (number->string pass-count) "/" (number->string total-count) " passed") 18))
            (display " | ")
            (display (pad-left (string-append (format-secs total-compile) " s") 10))
            (display " | ")
            (display (pad-left (string-append (format-secs total-run) " s") 10))
            (display " | ")
            (display (pad-left (string-append (format-secs total-wall) " s") 10))
            (display " | ")
            (display (pad-left (string-append (kb->mb-str (get-current-rss-kb)) " MB") 10))
            (display " | ")
            (display (pad-left (string-append (kb->mb-str (get-peak-rss-kb)) " MB") 10))
            (display " | ")
            (display (if (= pass-count total-count) "ALL PASS" "FAIL"))
            (newline)
            (display (pad-right "AVERAGE" 12))
            (display " | ")
            (display (pad-right "per benchmark" 18))
            (display " | ")
            (display (pad-left (string-append (format-secs (/ total-compile n)) " s") 10))
            (display " | ")
            (display (pad-left (string-append (format-secs (/ total-run n)) " s") 10))
            (display " | ")
            (display (pad-left (string-append (format-secs (/ total-wall n)) " s") 10))
            (display " | ")
            (display (pad-left "-" 10))
            (display " | ")
            (display (pad-left "-" 10))
            (display " |\n")
            (display "================================================================================================================\n")
            (write-markdown-report ordered-rows "build/jit-benchmark-report.md"
                                   total-compile total-run total-wall pass-count total-count)
            (display "Saved Markdown report to: build/jit-benchmark-report.md\n")
            (flush-output-port (current-output-port)))
          (let* ((b (car benches))
                 (row (run-single-jit-benchmark b))
                 (c-secs (list-ref row 3))
                 (r-secs (list-ref row 4))
                 (t-secs (list-ref row 5))
                 (ok? (list-ref row 8)))
            (print-row row)
            (loop (cdr benches)
                  (cons row rows)
                  (+ total-compile c-secs)
                  (+ total-run r-secs)
                  (+ total-wall t-secs)
                  (if ok? (+ pass-count 1) pass-count)
                  (+ total-count 1)))))))

(main)

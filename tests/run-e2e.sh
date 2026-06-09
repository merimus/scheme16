#!/bin/bash
set -e

# Create build directory if it doesn't exist
mkdir -p build

# List of test cases: "expression|expected_output"
TEST_CASES=(
    "0|0"
    "1|1"
    "42|42"
    "-5|-5"
    "(add1 5)|6"
    "(sub1 10)|9"
    "(+ 10 20)|30"
    "(- 50 20)|30"
    "(+ (add1 5) (sub1 10))|15"
    "(- (+ 10 20) (add1 2))|27"
    "(let ((x 5)) x)|5"
    "(let ((x 10) (y 20)) (+ x y))|30"
    "(let ((x 10)) (let ((x 20)) x))|20"
    "(let ((x 10)) (let ((y 20)) (let ((x (+ x y))) x)))|30"
    "(let ((x 2)) (let ((y (+ x 3))) (+ y x)))|7"
    "#t|#t"
    "#f|#f"
    "(= 5 5)|#t"
    "(= 5 6)|#f"
    "(< 3 5)|#t"
    "(> 3 5)|#f"
    "(if #t 10 20)|10"
    "(if #f 10 20)|20"
    "(if 0 100 200)|100"
    "(if (< 10 5) 1 2)|2"
    "(let ((x 10)) (if (= x 10) (+ x 5) (- x 5)))|15"
    "(cons 1 2)|(1 . 2)"
    "(cons (cons 1 2) 3)|((1 . 2) . 3)"
    "(cons 1 (cons 2 3))|(1 . (2 . 3))"
    "(car (cons 42 99))|42"
    "(cdr (cons 42 99))|99"
    "(let ((p (cons 10 20))) (+ (car p) (cdr p)))|30"
    "(let ((x 5)) (let ((p (cons x (add1 x)))) (+ (car p) (cdr p))))|11"
    "((lambda (x) (+ x 1)) 10)|11"
    "(let ((f (lambda (x) (+ x 5)))) (f 10))|15"
    "(let ((f (lambda (x y) (+ x y)))) (f 10 20))|30"
    "(let ((x 100)) (let ((f (lambda (y) (+ x y)))) (f 20)))|120"
    "(let ((x 10)) (let ((f (lambda (y) (let ((z 30)) (+ (+ x y) z))))) (f 20)))|60"
    "(let ((apply-twice (lambda (f x) (f (f x))))) (let ((add-three (lambda (y) (+ y 3)))) (apply-twice add-three 10)))|16"
    "(let ((make-adder (lambda (x) (lambda (y) (+ x y))))) (let ((add10 (make-adder 10))) (add10 20)))|30"
    "(let ((p1 (cons 1 2))) (let ((raw 42)) (let ((p2 (cons 3 4))) (let ((unused (trigger-stackmap-dump))) 99))))|--- Stackmap Dump Start ---
Frame Safe Point RetAddr: 0xHEX
Active Local Slots Count: 68, FrameSize: 68, ArgSlots: 0
  Local Slot [-2] ROOT Pointer: #<procedure>
  Local Slot [-3] ROOT Pointer: #<procedure>
  Local Slot [-4] ROOT Pointer: #<procedure>
  Local Slot [-5] ROOT Pointer: #<procedure>
  Local Slot [-6] ROOT Pointer: #<procedure>
  Local Slot [-7] ROOT Pointer: #<procedure>
  Local Slot [-8] ROOT Pointer: #<procedure>
  Local Slot [-9] ROOT Pointer: #<procedure>
  Local Slot [-10] ROOT Pointer: #<procedure>
  Local Slot [-11] ROOT Pointer: #<procedure>
  Local Slot [-12] ROOT Pointer: #<procedure>
  Local Slot [-13] ROOT Pointer: #<procedure>
  Local Slot [-14] ROOT Pointer: #<procedure>
  Local Slot [-15] ROOT Pointer: #<procedure>
  Local Slot [-16] ROOT Pointer: #<procedure>
  Local Slot [-17] ROOT Pointer: #<procedure>
  Local Slot [-18] ROOT Pointer: #<procedure>
  Local Slot [-19] ROOT Pointer: #<procedure>
  Local Slot [-20] ROOT Pointer: #<procedure>
  Local Slot [-21] ROOT Pointer: #<procedure>
  Local Slot [-22] ROOT Pointer: #<procedure>
  Local Slot [-23] ROOT Pointer: #<procedure>
  Local Slot [-24] ROOT Pointer: #<procedure>
  Local Slot [-25] ROOT Pointer: #<procedure>
  Local Slot [-26] ROOT Pointer: #<procedure>
  Local Slot [-27] ROOT Pointer: #<procedure>
  Local Slot [-28] ROOT Pointer: #<procedure>
  Local Slot [-29] ROOT Pointer: #<procedure>
  Local Slot [-30] ROOT Pointer: #<procedure>
  Local Slot [-31] ROOT Pointer: #<procedure>
  Local Slot [-32] ROOT Pointer: #<procedure>
  Local Slot [-33] ROOT Pointer: #<procedure>
  Local Slot [-34] ROOT Pointer: #<procedure>
  Local Slot [-35] ROOT Pointer: #<procedure>
  Local Slot [-36] ROOT Pointer: #<procedure>
  Local Slot [-37] ROOT Pointer: #<procedure>
  Local Slot [-38] ROOT Pointer: #<procedure>
  Local Slot [-39] ROOT Pointer: #<procedure>
  Local Slot [-40] ROOT Pointer: #<procedure>
  Local Slot [-41] ROOT Pointer: #<procedure>
  Local Slot [-42] ROOT Pointer: #<procedure>
  Local Slot [-43] ROOT Pointer: #<procedure>
  Local Slot [-44] ROOT Pointer: #<procedure>
  Local Slot [-45] ROOT Pointer: #<procedure>
  Local Slot [-46] ROOT Pointer: #<procedure>
  Local Slot [-47] ROOT Pointer: #<procedure>
  Local Slot [-48] ROOT Pointer: #<procedure>
  Local Slot [-49] ROOT Pointer: #<procedure>
  Local Slot [-50] ROOT Pointer: #<procedure>
  Local Slot [-51] ROOT Pointer: #<procedure>
  Local Slot [-52] ROOT Pointer: #<procedure>
  Local Slot [-53] ROOT Pointer: #<procedure>
  Local Slot [-54] ROOT Pointer: #<procedure>
  Local Slot [-55] ROOT Pointer: #<procedure>
  Local Slot [-56] ROOT Pointer: #<procedure>
  Local Slot [-57] ROOT Pointer: #<procedure>
  Local Slot [-58] ROOT Pointer: #<procedure>
  Local Slot [-59] ROOT Pointer: #<procedure>
  Local Slot [-60] ROOT Pointer: #<procedure>
  Local Slot [-61] ROOT Pointer: #<procedure>
  Local Slot [-62] ROOT Pointer: #<procedure>
  Local Slot [-63] ROOT Pointer: (1 . 2)
  Local Slot [-65] ROOT Pointer: (3 . 4)
--- Stackmap Dump End ---

99"
    "(let ((p1 (cons 1 2))) (let ((g1 (cons 3 4))) (let ((g2 (cons 3 4))) (let ((g3 (cons 3 4))) (let ((g4 (cons 3 4))) (let ((g5 (cons 3 4))) (let ((g6 (cons 3 4))) (let ((g7 (cons 3 4))) (let ((g8 (cons 3 4))) (let ((g9 (cons 3 4))) (let ((g10 (cons 3 4))) (let ((g11 (cons 3 4))) (let ((g12 (cons 3 4))) (let ((g13 (cons 3 4))) (let ((g14 (cons 3 4))) (let ((g15 (cons 3 4))) (let ((g16 (cons 3 4))) (let ((g17 (cons 3 4))) (let ((p2 (cons 99 100))) (cons (car p1) (car p2)))))))))))))))))))))|(1 . 99)"
    "(let-syntax ((my-and (syntax-rules () ((my-and) #t) ((my-and x) x) ((my-and x y ...) (if x (my-and y ...) #f))))) (my-and 10 20 30))|30"
    "(let-syntax ((my-and (syntax-rules () ((my-and) #t) ((my-and x) x) ((my-and x y ...) (if x (my-and y ...) #f))))) (my-and 10 #f 30))|#f"
    "(let-syntax ((my-or (syntax-rules () ((my-or) #f) ((my-or x) x) ((my-or x y ...) (let ((val x)) (if val val (my-or y ...))))))) (my-or #f 20 #f))|20"
    "(let-syntax ((double-add (syntax-rules () ((double-add val) (let ((x 10)) (+ val x)))))) (let ((x 5)) (double-add x)))|15"
    "'foo|foo"
    "(eq? 'foo 'foo)|#t"
    "(eq? 'foo 'bar)|#f"
    "(eq? (cons 1 2) (cons 1 2))|#f"
    "(let ((p (cons 1 2))) (eq? p p))|#t"
    "(integer? 42)|#t"
    "(integer? #t)|#f"
    "(boolean? #f)|#t"
    "(boolean? 10)|#f"
    "(symbol? 'hello)|#t"
    "(symbol? (cons 1 2))|#f"
    "(pair? (cons 1 2))|#t"
    "(pair? '())|#f"
    "(null? '())|#t"
    "(null? 10)|#f"
    "(let ((p '(a b c))) (car (cdr p)))|b"
    "(let ((p (cons 1 2))) (let ((unused (set-car! p 99))) (car p)))|99"
    "(let ((x 5)) (set-car! (cons 1 2) 99) (+ x 10))|15"
    "((lambda (x) (set-car! (cons 1 2) 99) (+ x 10)) 5)|15"
    "(letrec ((f (lambda (x) (set-car! (cons 1 2) 99) (+ x 10)))) (f 5))|15"
    "(string->symbol \"hello\")|hello"
    "(eq? (string->symbol \"foo\") 'foo)|#t"
    "(string-length \"hello\")|5"
    "(call/cc (lambda (c) (c 42)))|42"
    "(+ 10 (call/cc (lambda (c) (c 20))))|30"
    "(let ((f (lambda (k) (k 100) 200))) (call/cc f))|100"
    "(guard (ex ((eq? ex 'err) 99) (else 100)) (raise 'err))|99"
    "(guard (ex ((eq? ex 'other) 123)) (guard (ex ((eq? ex 'err) 99)) (raise 'other)))|123"
    "(let ((p (cons 10 20))) (let ((unused (collect-garbage))) (car p)))|10"
    "(let ((p (cons 1 2))) (let ((x (cons 3 4))) (let ((unused1 (collect-garbage))) (let ((unused2 (collect-garbage))) (cons (car p) (cdr x))))))|(1 . 4)"
    "(vector? (make-vector 3 99))|#t"
    "(vector? (cons 1 2))|#f"
    "(vector-length (make-vector 5 42))|5"
    "(let ((v (make-vector 3 10))) (vector-ref v 1))|10"
    "(let ((v (make-vector 3 10))) (vector-set! v 1 99) (vector-ref v 1))|99"
    "(bytevector? (make-bytevector 4 12))|#t"
    "(bytevector? (make-vector 4 12))|#f"
    "(string-append \"hello \" \"world\")|hello world"
    "(string-append (string-append \"foo\" \"bar\") \"baz\")|foobarbaz"
    "(code->string 65)|A"
    "(code->string 97)|a"
    "(quotient 10 3)|3"
    "(remainder 10 3)|1"
    "(modulo -10 3)|2"
    "(modulo 10 -3)|-2"
    "3.14|3.14"
    "(flonum? 3.14)|#t"
    "(flonum? 42)|#f"
    "(integer->flonum 42)|42"
    "(fl+ 1.5 2.5)|4"
    "(fl- 5.5 2.0)|3.5"
    "(fl* 2.0 3.5)|7"
    "(fl/ 10.0 4.0)|2.5"
    "(fl= 1.5 1.5)|#t"
    "(fl= 1.5 2.5)|#f"
    "(fl< 1.5 2.5)|#t"
    "(fl> 2.5 1.5)|#t"
    "(fl<= 1.5 1.5)|#t"
    "(fl<= 1.5 2.5)|#t"
    "(fl<= 2.5 1.5)|#f"
    "(fl>= 1.5 1.5)|#t"
    "(fl>= 2.5 1.5)|#t"
    "(fl>= 1.5 2.5)|#f"
    "(do ((i 0 (+ i 1)) (sum 0 (+ sum i))) ((= i 5) sum))|10"
    "(do ((i 1 (+ i 1))) ((> i 3) 'done))|done"
    "(letrec ((loop (lambda (n) (if (= n 0) 'done (loop (- n 1)))))) (loop 1000000))|done"
    "(letrec ((is-even? (lambda (n) (if (= n 0) #t (is-odd? (- n 1))))) (is-odd? (lambda (n) (if (= n 0) #f (is-even? (- n 1)))))) (is-even? 1000000))|#t"
    "(letrec ((sum (lambda (a b c d e f g h sum-val) (if (= a 0) sum-val (sum (- a 1) b c d e f g h (+ sum-val 1)))))) (sum 100000 2 3 4 5 6 7 8 0))|100000"
    "(vector? (allocate-raw-nursery-object 4 2))|#t"
    "(vector-length (allocate-raw-nursery-object 4 2))|2"
    "(let ((v (allocate-raw-nursery-object 4 2))) (vector-ref v 0))|#f"
    "(char? #\\a)|#t"
    "(char? 97)|#f"
    "(char->integer #\\a)|97"
    "(integer->char 97)|#\\a"
    "(char=? #\\a #\\a)|#t"
    "(char=? #\\a #\\b)|#f"
    "(char<? #\\a #\\b)|#t"
    "(char-alphabetic? #\\a)|#t"
    "(char-numeric? #\\0)|#t"
    "(char-whitespace? #\\space)|#t"
    "(char-upcase #\\a)|#\\A"
    "(char-downcase #\\A)|#\\a"
    "(string-ref \"abc\" 1)|#\\b"
    "(make-string 3 #\\x)|xxx"
    "(list->string (list #\\y #\\z))|yz"
    "(write #\\a)|#\\a"
    "(write (cons #\\a #\\b))|(#\\a . #\\b)"
    "(let ((p (open-input-string \"hello\"))) (let ((c1 (read-char p)) (c2 (read-char p))) (close-port p) (cons c1 c2)))|(#\\h . #\\e)"
    "(let ((p (open-output-string))) (write-char #\\a p) (write-char #\\b p) (let ((s (get-output-string p))) (close-port p) s))|ab"
    "(let ((p (open-output-string))) (write-string \"hello\" p) (let ((s (get-output-string p))) (close-port p) s))|hello"
    "(let ((p (open-input-bytevector (make-bytevector 3 65)))) (let ((c1 (read-char p)) (c2 (read-char p))) (close-port p) (cons c1 c2)))|(#\\A . #\\A)"
    "(let ((p (open-output-bytevector))) (write-char #\\x p) (let ((bv (get-output-bytevector p))) (close-port p) (bytevector-u8-ref bv 0)))|120"
    "(letrec ((f (lambda args (if (null? args) 0 (car args))))) (f (make-vector 10 99)))|#(99 99 99 99 99 99 99 99 99 99)"
)

if [ ! -f build/runtime.o ]; then
    gcc -Wall -g -pthread -c runtime/main.c -o build/runtime.o
fi

echo "Starting Scheme16 Parallel E2E Test Suite on Host..."
echo "================================================="

# Helper function to execute a single test case
run_test_case() {
    local i=$1
    local test_case=$2
    
    local expr=$(echo "$test_case" | cut -d'|' -f1)
    local expected=$(echo "$test_case" | cut -d'|' -f2-)
    
    local scm_file="build/temp_${i}.scm"
    local s_file="build/temp_${i}.s"
    local bin_file="build/temp_${i}_bin"
    local log_file="build/temp_${i}.log"
    
    echo "$expr" > "$scm_file"
    
    # Compile using host compiler
    if ! gosh -Isrc src/compile.scm < "$scm_file" > "$s_file" 2> "$log_file"; then
        local err_msg
        err_msg=$(cat "$log_file")
        {
            echo "FAIL: $expr"
            echo "--- Compiler Stderr ---"
            echo "$err_msg"
            echo "-----------------------"
        } > "$log_file"
        rm -f "$scm_file" "$s_file"
        return 1
    fi
    
    # Link with GCC
    if ! gcc -Wall -pthread -no-pie -rdynamic build/runtime.o "$s_file" -o "$bin_file" -ldl -lm 2>> "$log_file"; then
        local err_msg
        err_msg=$(cat "$log_file")
        {
            echo "FAIL: $expr"
            echo "--- Linker Stderr ---"
            echo "$err_msg"
            echo "---------------------"
        } > "$log_file"
        rm -f "$scm_file" "$s_file"
        return 1
    fi
    
    # Run native binary
    local output
    if ! output=$(echo "(1 . 2)" | SCHEME16_NURSERY_SIZE=4194304 SCHEME16_OLD_GEN_SIZE=16777216 timeout 10s "./$bin_file" 2>> "$log_file" | sed -E 's/RetAddr: 0x[0-9a-f]+/RetAddr: 0xHEX/'); then
        local err_msg
        err_msg=$(cat "$log_file")
        {
            echo "FAIL: $expr"
            echo "--- Runtime Stderr ---"
            echo "$err_msg"
            echo "----------------------"
        } > "$log_file"
        rm -f "$scm_file" "$s_file" "$bin_file"
        return 1
    fi
    
    # Cleanup
    rm -f "$scm_file" "$s_file" "$bin_file"
    
    if [ "$output" = "$expected" ]; then
        echo "PASS: $expr" > "$log_file"
        return 0
    else
        {
            echo "FAIL: $expr"
            echo "--- Expected ---"
            echo "$expected"
            echo "--- Got ---"
            echo "$output"
            echo "----------------"
        } > "$log_file"
        return 1
    fi
}

export -f run_test_case

passed=0
failed=0
log_files=()

# Launch all tests in parallel
for i in "${!TEST_CASES[@]}"; do
    run_test_case "$i" "${TEST_CASES[$i]}" &
    log_files+=("build/temp_${i}.log")
done

# Wait for all tests to complete
wait

# Process results sequentially to maintain stable output ordering
for log in "${log_files[@]}"; do
    if grep -q "^PASS:" "$log"; then
        cat "$log"
        passed=$((passed + 1))
    else
        cat "$log"
        failed=$((failed + 1))
    fi
    rm -f "$log"
done

echo "================================================="
echo "Test Summary: $passed passed, $failed failed."

if [ $failed -gt 0 ]; then
    exit 1
else
    exit 0
fi

#!/bin/bash

mkdir -p build

CHIBI_SUITES=(
    "primitive"
    "derived"
    "equivalence"
    "numeric"
    "vectors-strings"
    "char"
    "lazy"
    "process-context"
    "records"
    "file"
    "exceptions"
    "read"
    "write"
    "values"
    "parameters"
    "case-lambda"
    "inexact"
    "complex"
    "time"
)

run_suite() {
    local suite=$1
    local target=$2  # "host" or "stage3"
    local log_file="build/chibi_${suite}_${target}.log"
    local run_log="build/chibi_${suite}_${target}_run.log"
    
    if [ "$target" = "host" ]; then
        # Compile using host compiler
        if ! gosh -I src src/compile.scm "tests/chibi/run-${suite}.scm" > "build/chibi_${suite}_host.s" 2> "$log_file"; then
            echo "FAIL: $suite (Host Compilation)"
            cat "$log_file" >&2
            return 1
        fi
    else
        # Compile using Stage 3 bootstrapped compiler
        if ! SCHEME16_OLD_GEN_SIZE=1073741824 SCHEME16_NURSERY_SIZE=268435456 ./build/stage3 "tests/chibi/run-${suite}.scm" > "build/chibi_${suite}_stage3.s" 2> "$log_file"; then
            echo "FAIL: $suite (Stage 3 Compilation)"
            cat "$log_file" >&2
            return 1
        fi
    fi
    
    # Link using GCC
    if ! gcc -O2 -fno-omit-frame-pointer -pthread -no-pie -o "build/chibi_${suite}_${target}" "build/chibi_${suite}_${target}.s" build/runtime_standalone.o -ldl -lm > "$log_file" 2>&1; then
        echo "FAIL: $suite (${target} Linkage)"
        cat "$log_file" >&2
        return 1
    fi
    
    # Run and verify
    if ! SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 "build/chibi_${suite}_${target}" < /dev/null > "$run_log" 2>&1; then
        echo "FAIL: $suite (${target} Execution)"
        cat "$run_log" >&2
        rm -f "$run_log"
        return 1
    fi
    
    # Success
    echo "PASS: $suite (${target})" > "$log_file"
    cat "$run_log" >> "$log_file"
    rm -f "$run_log"
    return 0
}

# Precompile C runtime standalone once
if [ ! -f build/runtime_standalone.o ]; then
    gcc -O2 -fno-omit-frame-pointer -pthread -c runtime/main.c -o build/runtime_standalone.o
fi

echo "================================================="
echo "Launching Chibi Compliance Tests in Parallel..."
echo "================================================="

# Launch all host suites in parallel
for suite in "${CHIBI_SUITES[@]}"; do
    run_suite "$suite" "host" &
done

# Launch all stage3 suites in parallel
for suite in "${CHIBI_SUITES[@]}"; do
    run_suite "$suite" "stage3" &
done

# Wait for all suites to complete
wait

failed=0
for target in "host" "stage3"; do
    echo ""
    echo "================================================="
    echo "Chibi R7RS Compliance Tests ($target) Results:"
    echo "================================================="
    for suite in "${CHIBI_SUITES[@]}"; do
        log="build/chibi_${suite}_${target}.log"
        if [ -f "$log" ]; then
            if grep -q "^FAIL:" "$log"; then
                failed=$((failed + 1))
                echo -e "\033[0;31m>>> $suite ($target) FAILED:\033[0m"
                cat "$log"
                echo ""
            else
                # Extract and print PASS lines and test results cleanly
                summary_line=$(grep -v "^PASS:" "$log" | tr '\n' ' ')
                echo "PASS: $suite ($target) -- $summary_line"
            fi
            rm -f "$log"
        fi
    done
done

echo ""
echo "================================================="
if [ $failed -gt 0 ]; then
    echo -e "\033[0;31mCHIBI COMPLIANCE SUMMARY: $failed TEST SUITE(S) FAILED!\033[0m"
    exit 1
else
    echo -e "\033[0;32mCHIBI COMPLIANCE SUMMARY: ALL TEST SUITES PASSED SUCCESSFULLY!\033[0m"
    exit 0
fi

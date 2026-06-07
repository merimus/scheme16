#!/bin/bash
# Gabriel Benchmarks Runner with Runtime & Memory limits
set -e

BENCHMARKS=("tak" "takl" "div" "destruct" "deriv" "nqueens" "ctak_gc" "nboyer" "sboyer" "mazefun" "nestedloop" "paraffins" "puzzle" "dderiv" "fft" "sort1" "triangle")
NURSERY_LIMIT=${NURSERY_LIMIT:-16777216} # Default 16MB nursery size
TIMEOUT_LIMIT="20s"   # 20 seconds timeout

echo "============================================="
echo "Running Scheme16 Gabriel Benchmark Suite"
echo "Nursery Memory Limit: $((NURSERY_LIMIT / 1024 / 1024)) MB"
echo "Timeout Limit: $TIMEOUT_LIMIT"
echo "============================================="

mkdir -p build

for b in "${BENCHMARKS[@]}"; do
    echo -n "Running benchmark: $b ... "
    
    # 1. Compile to assembly
    SCHEME16_OLD_GEN_SIZE=1073741824 SCHEME16_NURSERY_SIZE=268435456 ./build/stage3 "tests/gabriel/$b.scm" > "build/$b.s" 2>/dev/null
    
    if [ ! -f build/runtime_standalone.o ]; then
        gcc -g -Wall -pthread -c -DSTANDALONE runtime/main.c -o build/runtime_standalone.o
    fi
    
    # 2. Link with runtime
    gcc -g -Wall -pthread -no-pie -rdynamic build/runtime_standalone.o "build/$b.s" -o "build/$b" -ldl -lm
    
    # 3. Execute with timeout and nursery limits
    cp tests/gabriel/input.txt .
    START_TIME=$(date +%s.%N)
    set +e
    RESULT=$(SCHEME16_NURSERY_SIZE=$NURSERY_LIMIT SCHEME16_OLD_GEN_SIZE=1073741824 timeout $TIMEOUT_LIMIT "./build/$b" 2>&1)
    EXIT_CODE=$?
    set -e
    END_TIME=$(date +%s.%N)
    rm -f input.txt
    
    CLEAN_RESULT=$(echo "$RESULT" | grep -v "^\[GC\]" || true)
    if [ $EXIT_CODE -eq 0 ]; then
        DURATION=$(echo "$END_TIME - $START_TIME" | bc)
        echo -e "\e[32mPASS\e[0m (${DURATION:0:5}s)"
        echo "  Output: $CLEAN_RESULT"
    elif [ $EXIT_CODE -eq 124 ]; then
        echo -e "\e[31mTIMEOUT\e[0m ($TIMEOUT_LIMIT expired)"
    else
        echo -e "\e[31mFAIL\e[0m (Exit code: $EXIT_CODE)"
        echo "  Error: $CLEAN_RESULT"
    fi
done
echo "============================================="

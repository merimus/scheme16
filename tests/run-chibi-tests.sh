#!/bin/bash
set -e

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

echo "================================================="
echo "Running Chibi R7RS Compliance Tests on Host..."
echo "================================================="

for suite in "${CHIBI_SUITES[@]}"; do
    echo ">>> Testing: $suite (Host)..."
    # Compile using host compiler
    gosh -I src src/compile.scm "tests/chibi/run-$suite.scm" > "build/chibi_${suite}_host.s"
    # Link using GCC
    gcc -O2 -fno-omit-frame-pointer -no-pie -o "build/chibi_${suite}_host" "build/chibi_${suite}_host.s" runtime/main.c -ldl -lm
    # Run and verify
    SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=67108864 "build/chibi_${suite}_host" < /dev/null
done

echo "================================================="
echo "Running Chibi R7RS Compliance Tests on Bootstrapped Stage 3..."
echo "================================================="

for suite in "${CHIBI_SUITES[@]}"; do
    echo ">>> Testing: $suite (Bootstrapped Stage 3)..."
    # Compile using Stage 3 bootstrapped compiler
    SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=268435456 ./build/stage3 "tests/chibi/run-$suite.scm" > "build/chibi_${suite}_stage3.s"
    # Link using GCC
    gcc -O2 -fno-omit-frame-pointer -no-pie -o "build/chibi_${suite}_stage3" "build/chibi_${suite}_stage3.s" runtime/main.c -ldl -lm
    # Run and verify
    SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=67108864 "build/chibi_${suite}_stage3" < /dev/null
done

echo "================================================="
echo "All Chibi R7RS Compliance Tests Passed Successfully!"
echo "================================================="

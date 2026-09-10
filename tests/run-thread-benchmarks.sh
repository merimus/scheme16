#!/bin/bash
# Multi-threaded Benchmarks Runner for Scheme16
set -e

BENCHMARKS=("pmc_pi" "pmerge_sort" "pprimes")
THREADS=(1 2 4)

# Default arguments for benchmarks
declare -A ARGS
ARGS["pmc_pi"]="10000000"
ARGS["pmerge_sort"]="200000"
ARGS["pprimes"]="500000"

echo "====================================================="
echo "Building Multi-threaded Benchmarks with Stage 3..."
echo "====================================================="
mkdir -p build

for b in "${BENCHMARKS[@]}"; do
    echo "Compiling $b.scm..."
    SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 "tests/gabriel/$b.scm" > "build/$b.s"
    ${CC:-clang-19} -O2 -Wall -pthread -no-pie -rdynamic build/runtime.o "build/$b.s" -o "build/$b" -ldl -lm
done

echo ""
echo "====================================================="
echo "Running Multi-threaded Benchmarks..."
echo "====================================================="

for b in "${BENCHMARKS[@]}"; do
    echo "Benchmark: $b (Input size: ${ARGS[$b]})"
    echo "-----------------------------------------------------"
    
    t1_time=0
    
    for t in "${THREADS[@]}"; do
        START_TIME=$(date +%s.%N)
        RESULT=$(SCHEME16_NURSERY_SIZE=67108864 SCHEME16_OLD_GEN_SIZE=268435456 "./build/$b" "$t" "${ARGS[$b]}" 2>&1)
        END_TIME=$(date +%s.%N)
        
        DURATION=$(echo "$END_TIME - $START_TIME" | bc)
        
        # Ensure a trailing zero if the result starts with dot
        if [[ $DURATION == .* ]]; then
            DURATION="0$DURATION"
        fi
        
        if [ "$t" -eq 1 ]; then
            t1_time=$DURATION
            echo "  Threads: $t | Time: ${DURATION:0:5}s | Speedup: 1.00x"
        else
            SPEEDUP=$(echo "scale=2; $t1_time / $DURATION" | bc)
            if [[ $SPEEDUP == .* ]]; then
                SPEEDUP="0$SPEEDUP"
            fi
            echo "  Threads: $t | Time: ${DURATION:0:5}s | Speedup: ${SPEEDUP}x"
        fi
        
        if [[ "$RESULT" == *"FAILED"* || "$RESULT" == *"Runtime Error"* ]]; then
            echo "    FAILED: $RESULT"
            exit 1
        fi
    done
    echo "-----------------------------------------------------"
done

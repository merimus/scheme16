#!/bin/bash
set -e

echo "--- Testing Phase 3 Linux perf JIT Map Generation ---"

if [ -n "$COMPILER" ]; then
    COMPILER_BIN="$COMPILER"
elif [ -f "./build/stage3" ]; then
    COMPILER_BIN="./build/stage3"
elif [ -f "./build/stage-dev" ]; then
    COMPILER_BIN="./build/stage-dev"
else
    COMPILER_BIN=".bin/scheme16"
fi
SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 "$COMPILER_BIN" tests/test-threads.scm > build/test-perf.s
${CC:-clang-19} -Wall -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime.o build/test-perf.s -o build/test-perf -ldl -lm

# Clean up any existing /tmp/perf-*.map files for this test
PID_FILE="/tmp/perf-test-pid.txt"

# Run test-perf binary with SCHEME16_PERF_MAP=1
SCHEME16_PERF_MAP=1 ./build/test-perf > /dev/null 2>&1 &
PERF_PID=$!
wait $PERF_PID

MAP_FILE="/tmp/perf-${PERF_PID}.map"

if [ -f "$MAP_FILE" ]; then
    echo "PASS: /tmp/perf-${PERF_PID}.map created successfully"
else
    echo "FAIL: JIT map file $MAP_FILE was not created"
    exit 1
fi

LINE_COUNT=$(wc -l < "$MAP_FILE")
if [ "$LINE_COUNT" -gt 0 ]; then
    echo "PASS: Found $LINE_COUNT JIT map symbol entries"
else
    echo "FAIL: JIT map file $MAP_FILE is empty"
    rm -f "$MAP_FILE"
    exit 1
fi

# Verify format of first 5 entries (hex_addr hex_size symbol_name)
head -n 5 "$MAP_FILE" | while read -r addr size name; do
    if [[ "$addr" =~ ^[0-9a-fA-F]+$ ]] && [[ "$size" =~ ^[0-9a-fA-F]+$ ]] && [ -n "$name" ]; then
        echo "PASS: Entry format valid ($addr $size $name)"
    else
        echo "FAIL: Invalid entry format ($addr $size $name)"
        rm -f "$MAP_FILE"
        exit 1
    fi
done

# Clean up map file
rm -f "$MAP_FILE"

echo "All Phase 3 Linux perf JIT Map verification checks passed!"

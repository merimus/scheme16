#!/usr/bin/env bash
set -e

echo "=== Running Native Atomic & Hardware Concurrency Test Suite ==="

COMPILER=${COMPILER:-./build/stage-dev}
CC=${CC:-clang-19}
RUNTIME_OBJ=${RUNTIME_OBJ:-build/runtime_standalone.o}
STDLIB=${STDLIB:-build/stdlib/libscheme16_stdlib.a}

# 1. Compile and run via AT&T Assembly (.s) backend
echo "[1/3] Testing Atomics via AT&T Assembly Backend (.s)..."
$COMPILER --use-stdlib tests/test-atomics.scm > build/test-atomics.s
$CC -O2 -no-pie $RUNTIME_OBJ build/test-atomics.s $STDLIB -o build/test-atomics-s -ldl -lm -lpthread
./build/test-atomics-s

# 2. Compile and run via Direct ELF64 Object (.o) backend
echo "[2/3] Testing Atomics via Direct ELF64 Object Backend (.o)..."
$COMPILER --use-stdlib --emit-obj build/test-atomics-direct.o tests/test-atomics.scm
$CC -O2 -no-pie $RUNTIME_OBJ build/test-atomics-direct.o $STDLIB -o build/test-atomics-o -ldl -lm -lpthread
./build/test-atomics-o

# 3. Verify Direct Hardware Instructions & Zero Overhead Invariants
echo "[3/3] Verifying Direct Hardware Instructions & Zero Overhead Invariants..."
$COMPILER --freestanding --freestanding-thread-getter=%gs:32 tests/test-atomics.scm > build/test-atomics-fs.s

# Check instructions
grep -q "pause" build/test-atomics-fs.s || (echo "FAIL: pause instruction missing" && exit 1)
grep -q "mfence" build/test-atomics-fs.s || (echo "FAIL: mfence instruction missing" && exit 1)
grep -q "sfence" build/test-atomics-fs.s || (echo "FAIL: sfence instruction missing" && exit 1)
grep -q "lfence" build/test-atomics-fs.s || (echo "FAIL: lfence instruction missing" && exit 1)
grep -q "lock cmpxchgq" build/test-atomics-fs.s || (echo "FAIL: lock cmpxchgq instruction missing" && exit 1)
grep -q "lock xaddq" build/test-atomics-fs.s || (echo "FAIL: lock xaddq instruction missing" && exit 1)
grep -q "xchgq %rax, (%rcx)" build/test-atomics-fs.s || (echo "FAIL: xchgq instruction missing" && exit 1)

echo "  PASS: pause, mfence, sfence, lfence, lock cmpxchgq, lock xaddq, and xchgq emitted directly"
echo "=== All Native Atomic & Concurrency Tests Passed! ==="

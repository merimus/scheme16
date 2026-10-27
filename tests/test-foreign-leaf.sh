#!/usr/bin/env bash
set -e

echo "=== Running Fast / Leaf FFI (define-foreign-leaf) Test Suite ==="

COMPILER=${COMPILER:-./build/stage-dev}
CC=${CC:-clang-19}
RUNTIME_OBJ=${RUNTIME_OBJ:-build/runtime_standalone.o}
STDLIB=${STDLIB:-build/stdlib/libscheme16_stdlib.a}

# 1. Compile C helper functions
echo "[1/4] Compiling Leaf C helper library..."
$CC -O2 -c tests/test-foreign-leaf-helpers.c -o build/test-foreign-leaf-helpers.o

# 2. Compile and run via AT&T Assembly (.s) backend
echo "[2/4] Testing Leaf FFI via AT&T Assembly Backend (.s)..."
$COMPILER --use-stdlib tests/test-foreign-leaf.scm > build/test-foreign-leaf.s
$CC -O2 -no-pie $RUNTIME_OBJ build/test-foreign-leaf.s build/test-foreign-leaf-helpers.o $STDLIB -o build/test-foreign-leaf-s -ldl -lm
./build/test-foreign-leaf-s

# 3. Compile and run via Direct ELF64 Object (.o) backend
echo "[3/4] Testing Leaf FFI via Direct ELF64 Object Backend (.o)..."
$COMPILER --use-stdlib --emit-obj build/test-foreign-leaf-direct.o tests/test-foreign-leaf.scm
$CC -O2 -no-pie $RUNTIME_OBJ build/test-foreign-leaf-direct.o build/test-foreign-leaf-helpers.o $STDLIB -o build/test-foreign-leaf-o -ldl -lm
./build/test-foreign-leaf-o

# 4. Verify Freestanding / Zero Overhead Invariants
echo "[4/4] Verifying Freestanding & Zero Stackmap Invariants..."
$COMPILER --freestanding --freestanding-thread-getter=%gs:32 tests/test-foreign-leaf.scm > build/test-foreign-leaf-fs.s

# Extract the leaf call sequence for k_smp_get_current_cpu
CALL_SEQ=$(grep -B 4 -A 3 "call k_smp_get_current_cpu" build/test-foreign-leaf-fs.s)
echo "$CALL_SEQ"

if echo "$CALL_SEQ" | grep -q "%gs:"; then
    echo "FAIL: Leaf foreign call accessed %gs segment"
    exit 1
fi
if echo "$CALL_SEQ" | grep -q "current_thread_descriptor"; then
    echo "FAIL: Leaf foreign call accessed current_thread_descriptor"
    exit 1
fi
if echo "$CALL_SEQ" | grep -q "176(%r11)"; then
    echo "FAIL: Leaf foreign call flushed nursery register (%r15)"
    exit 1
fi
if echo "$CALL_SEQ" | grep -q "safepoint"; then
    echo "FAIL: Leaf foreign call registered a GC safepoint"
    exit 1
fi

echo "  PASS: Leaf call has zero thread descriptor accesses, zero nursery flushes, and zero safepoints"
echo "=== All Fast / Leaf FFI Tests Passed! ==="

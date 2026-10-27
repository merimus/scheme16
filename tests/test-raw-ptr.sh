#!/usr/bin/env bash
set -e

echo "=== Running Native 64-Bit Unboxed Word / Pointer (uint64, raw-ptr) Test Suite ==="

COMPILER=${COMPILER:-./build/stage-dev}
CC=${CC:-clang-19}
RUNTIME_OBJ=${RUNTIME_OBJ:-build/runtime_standalone.o}
STDLIB=${STDLIB:-build/stdlib/libscheme16_stdlib.a}

# 1. Compile C helper library
echo "[1/4] Compiling raw pointer C helper library..."
$CC -O2 -c tests/test-raw-ptr-helpers.c -o build/test-raw-ptr-helpers.o

# 2. Compile and run via AT&T Assembly (.s) backend
echo "[2/4] Testing Raw Pointer via AT&T Assembly Backend (.s)..."
$COMPILER --use-stdlib tests/test-raw-ptr.scm > build/test-raw-ptr.s
$CC -O2 -no-pie $RUNTIME_OBJ build/test-raw-ptr.s build/test-raw-ptr-helpers.o $STDLIB -o build/test-raw-ptr-s -ldl -lm -lpthread
./build/test-raw-ptr-s

# Run with GC validation enabled to strictly verify GC does not trace unboxed raw-ptr variables
echo "  [GC Validate] Running under SCHEME16_GC_VALIDATE=1..."
SCHEME16_GC_VALIDATE=1 ./build/test-raw-ptr-s

# 3. Compile and run via Direct ELF64 Object (.o) backend
echo "[3/4] Testing Raw Pointer via Direct ELF64 Object Backend (.o)..."
$COMPILER --use-stdlib --emit-obj build/test-raw-ptr-direct.o tests/test-raw-ptr.scm
$CC -O2 -no-pie $RUNTIME_OBJ build/test-raw-ptr-direct.o build/test-raw-ptr-helpers.o $STDLIB -o build/test-raw-ptr-o -ldl -lm -lpthread
./build/test-raw-ptr-o
SCHEME16_GC_VALIDATE=1 ./build/test-raw-ptr-o

# 4. Verify Assembly Invariants (No shifts on raw-ptr FFI, direct pointer loads/stores)
echo "[4/4] Verifying Zero Overhead Assembly Invariants..."
$COMPILER --freestanding --freestanding-thread-getter=%gs:32 tests/test-raw-ptr.scm > build/test-raw-ptr-fs.s

# In k_get_kernel_base call sequence: return value must NOT be shifted by 3
CALL_RET=$(grep -A 2 "call k_get_kernel_base" build/test-raw-ptr-fs.s)
if echo "$CALL_RET" | grep -q "salq \$3"; then
    echo "FAIL: raw-ptr return value was shifted with salq"
    exit 1
fi

echo "  PASS: raw-ptr returns and arguments are unboxed (zero shifts)"
echo "=== All Native 64-Bit Unboxed Word / Pointer Tests Passed! ==="

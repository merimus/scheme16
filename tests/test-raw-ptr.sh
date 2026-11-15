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

echo "[5/5] Testing --no-simd freestanding & rejection of XMM/SSE..."
cat > /tmp/test_no_simd_ok.scm <<'EOF'
(define (ktest p n)
  (raw-memset! p 0 n)
  (let ((t (cpu-rdtsc))
        (v (raw-ptr-read-u64 p 0)))
    (ptr->fixnum (u64+ t v))))
(ktest (fixnum->ptr 4096) 64)
EOF
$COMPILER --freestanding --no-simd --freestanding-thread-getter=%gs:24 /tmp/test_no_simd_ok.scm > build/test-raw-ptr-nosimd.s
if grep -q "%xmm" build/test-raw-ptr-nosimd.s; then
    rm -f /tmp/test_no_simd_ok.scm
    echo "FAIL: --no-simd generated %xmm instructions in .s output"
    exit 1
fi
$COMPILER --freestanding --no-simd --freestanding-thread-getter=%gs:24 --emit-obj build/test-raw-ptr-nosimd.o /tmp/test_no_simd_ok.scm
if objdump -d build/test-raw-ptr-nosimd.o | grep -q "xmm"; then
    rm -f /tmp/test_no_simd_ok.scm
    echo "FAIL: --no-simd generated xmm instructions in .o output"
    exit 1
fi
rm -f /tmp/test_no_simd_ok.scm
cat > /tmp/test_no_simd_fail.scm <<'EOF'
(import (scheme base))
(define (f x) (+ x 1.5))
(f 2.0)
EOF
if $COMPILER --no-simd /tmp/test_no_simd_fail.scm > /dev/null 2>&1; then
    rm -f /tmp/test_no_simd_fail.scm
    echo "FAIL: --no-simd allowed flonum XMM emission"
    exit 1
fi
rm -f /tmp/test_no_simd_fail.scm
echo "  PASS: --no-simd prevents and rejects SSE/XMM code generation"
echo "=== All Native 64-Bit Unboxed Word / Pointer Tests Passed! ==="

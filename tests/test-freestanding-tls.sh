#!/usr/bin/env bash
set -e

echo "=== Running Freestanding Thread Getter E2E Test Suite ==="

COMPILER=${COMPILER:-./build/stage-dev}
TEST_SRC="tests/test-min.scm"

# 1. Unit Tests via gosh
echo "[1/6] Running Unit Tests (gosh)..."
gosh -Isrc tests/test-freestanding-tls.scm

# 2. Option A: Segment-Relative (%gs:32, %fs:16, %gs:0x20)
echo "[2/6] Testing Option A: Segment-Relative (%gs:32, %fs:16)..."
# 2a. Assembly output
$COMPILER --freestanding --freestanding-thread-getter=%gs:32 $TEST_SRC > build/test-gs.s
if ! grep -q "movq %gs:32, %r11" build/test-gs.s; then
    echo "FAIL: expected 'movq %gs:32, %r11' in build/test-gs.s"
    exit 1
fi
echo "  PASS: --freestanding-thread-getter=%gs:32 emits 'movq %gs:32, %r11'"

# 2b. Direct ELF64 object emission
$COMPILER --freestanding --freestanding-thread-getter=%gs:32 $TEST_SRC -o build/test-gs.o
if ! objdump -d build/test-gs.o | grep -q "%gs:0x20,%r11"; then
    echo "FAIL: expected '%gs:0x20,%r11' in objdump of build/test-gs.o"
    exit 1
fi
echo "  PASS: Direct ELF64 object contains %gs:0x20,%r11"

# 2c. Combined --freestanding=%gs:0x28
$COMPILER --freestanding=%gs:0x28 $TEST_SRC > build/test-gs-comb.s
if ! grep -q "movq %gs:40, %r11" build/test-gs-comb.s; then
    echo "FAIL: expected 'movq %gs:40, %r11' in build/test-gs-comb.s"
    exit 1
fi
echo "  PASS: --freestanding=%gs:0x28 emits 'movq %gs:40, %r11'"

# 2d. Combined --kernel=%fs:16
$COMPILER --kernel=%fs:16 $TEST_SRC -o build/test-fs.o
if ! objdump -d build/test-fs.o | grep -q "%fs:0x10,%r11"; then
    echo "FAIL: expected '%fs:0x10,%r11' in objdump of build/test-fs.o"
    exit 1
fi
echo "  PASS: --kernel=%fs:16 emits %fs:0x10,%r11 in ELF object"

# 3. Option B: Dedicated Register (%r12)
echo "[3/6] Testing Option B: Dedicated Register Reservation (%r12)..."
$COMPILER --freestanding --freestanding-thread-getter=%r12 $TEST_SRC > build/test-r12.s
if ! grep -q "movq %r12, %r11" build/test-r12.s; then
    echo "FAIL: expected 'movq %r12, %r11' in build/test-r12.s"
    exit 1
fi
echo "  PASS: --freestanding-thread-getter=%r12 emits 'movq %r12, %r11'"

# 4. Option C: Pluggable func / msr / sym
echo "[4/6] Testing Option C: Pluggable func, msr, sym..."
# 4a. Function call getter
$COMPILER --freestanding --freestanding-thread-getter=func:k_get_current_thread $TEST_SRC > build/test-func.s
if ! grep -q "call.*k_get_current_thread" build/test-func.s; then
    echo "FAIL: expected 'call k_get_current_thread' in build/test-func.s"
    exit 1
fi
echo "  PASS: func:k_get_current_thread emits 'call k_get_current_thread'"

# 4b. MSR getter
$COMPILER --freestanding --freestanding-thread-getter=msr:0xc0000101 $TEST_SRC -o build/test-msr.o
if ! objdump -d build/test-msr.o | grep -q "rdmsr"; then
    echo "FAIL: expected 'rdmsr' in objdump of build/test-msr.o"
    exit 1
fi
echo "  PASS: msr:0xc0000101 emits 'rdmsr' in direct ELF object"

# 4c. Custom symbol getter
$COMPILER --freestanding --freestanding-thread-getter=sym:sagos_cpu_thread $TEST_SRC -o build/test-sym.o
if ! objdump -r build/test-sym.o | grep -q "sagos_cpu_thread"; then
    echo "FAIL: expected relocation for sagos_cpu_thread in build/test-sym.o"
    exit 1
fi
echo "  PASS: sym:sagos_cpu_thread emits R_X86_64_PC32 relocation for sagos_cpu_thread"

# 5. Environment Variable SCHEME16_FREESTANDING_THREAD_GETTER
echo "[5/6] Testing Environment Variable SCHEME16_FREESTANDING_THREAD_GETTER..."
SCHEME16_FREESTANDING_THREAD_GETTER="%gs:32" $COMPILER $TEST_SRC > build/test-env.s
if ! grep -q "movq %gs:32, %r11" build/test-env.s; then
    echo "FAIL: SCHEME16_FREESTANDING_THREAD_GETTER=%gs:32 did not emit 'movq %gs:32, %r11'"
    exit 1
fi
echo "  PASS: SCHEME16_FREESTANDING_THREAD_GETTER=%gs:32 honored"

# 6. Default Freestanding Behavior (Backward Compatibility)
echo "[6/6] Testing Default Freestanding Backward Compatibility..."
$COMPILER --freestanding $TEST_SRC > build/test-default-fs.s
if ! grep -q "movq current_thread_descriptor(%rip), %r11" build/test-default-fs.s; then
    echo "FAIL: default freestanding mode did not emit 'movq current_thread_descriptor(%rip), %r11'"
    exit 1
fi
echo "  PASS: Default freestanding mode emits 'movq current_thread_descriptor(%rip), %r11'"

echo "=== All Freestanding Thread Getter Tests Passed! ==="

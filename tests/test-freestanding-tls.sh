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

# 7. Per-CPU gc_pending, in_c_runtime, and Join-Point GC Polling
echo "[7/7] Testing --freestanding-gc-pending, --freestanding-in-c-runtime, and Join-Point GC Polling..."
cat > build/test-gc-poll-fs.scm << 'EOF'
(import (scheme base) (srfi 143))
(define (ext-call x)
  (%foreign-call "c_helper" (int) int x))
(define (loop-with-gc n)
  (let loop ((i 0))
    (if (fx<? i n)
        (loop (fx+ i 1))
        i)))
(define (loop-noalloc n)
  (declare (no-alloc) (no-preempt))
  (let loop ((i 0))
    (if (fx<? i n)
        (loop (fx+ i 1))
        i)))
(ext-call (loop-with-gc 5))
(ext-call (loop-noalloc 5))
EOF

$COMPILER --freestanding --no-simd \
    --freestanding-thread-getter="%gs:24" \
    --freestanding-gc-pending="%gs:56" \
    --freestanding-in-c-runtime="%gs:60" \
    build/test-gc-poll-fs.scm > build/test-gc-poll-fs.s

if ! grep -q "cmpl \$0, %gs:56" build/test-gc-poll-fs.s; then
    echo "FAIL: expected 'cmpl \$0, %gs:56' in build/test-gc-poll-fs.s"
    exit 1
fi
if ! grep -q "movl \$1, %gs:60" build/test-gc-poll-fs.s || ! grep -q "movl \$0, %gs:60" build/test-gc-poll-fs.s; then
    echo "FAIL: expected movl \$1/\$0, %gs:60 in build/test-gc-poll-fs.s"
    exit 1
fi
if grep -q "gc_pending(%rip)\|in_c_runtime(%rip)" build/test-gc-poll-fs.s; then
    echo "FAIL: unexpected legacy rip-relative gc_pending/in_c_runtime in build/test-gc-poll-fs.s"
    exit 1
fi
# At least 4 checks in -S: main + ext-call + loop-with-gc prologue + loop-with-gc join-point (loop-noalloc excluded)
gc_chk_count=$(grep -c "cmpl \$0, %gs:56" build/test-gc-poll-fs.s || true)
if [ "$gc_chk_count" -lt 4 ]; then
    echo "FAIL: expected join-point gc check (>=4 checks total, got $gc_chk_count)"
    exit 1
fi
# Verify no-alloc helper skips join-point and prologue GC check by compiling isolated --compile-lib modules
cat > build/test-noalloc-loop.sld << 'EOF'
(define-library (test noalloc)
  (export spin-noalloc)
  (begin
    (define (spin-noalloc n)
      (declare (no-alloc) (no-preempt))
      (let loop ((i n))
        (if (eq? i 0)
            0
            (loop 0))))))
EOF
cat > build/test-gc-loop.sld << 'EOF'
(define-library (test gcloop)
  (export spin-gc)
  (begin
    (define (spin-gc n)
      (let loop ((i n))
        (if (eq? i 0)
            0
            (loop 0))))))
EOF
$COMPILER --freestanding --no-simd --freestanding-thread-getter="%gs:24" --freestanding-gc-pending="%gs:56" \
    --compile-lib build/test-noalloc-loop.sld -i build/test-noalloc-loop.s16i -S build/test-noalloc-loop.s
$COMPILER --freestanding --no-simd --freestanding-thread-getter="%gs:24" --freestanding-gc-pending="%gs:56" \
    --compile-lib build/test-gc-loop.sld -i build/test-gc-loop.s16i -S build/test-gc-loop.s
noalloc_chk_count=$(grep -c "cmpl \$0, %gs:56" build/test-noalloc-loop.s || true)
gcloop_chk_count=$(grep -c "cmpl \$0, %gs:56" build/test-gc-loop.s || true)
if [ "$noalloc_chk_count" -ne 0 ]; then
    echo "FAIL: expected 0 GC checks for pure no-alloc library, got $noalloc_chk_count"
    exit 1
fi
if [ "$gcloop_chk_count" -lt 2 ]; then
    echo "FAIL: expected proc + join-point GC checks (>=2) for normal loop library, got $gcloop_chk_count"
    exit 1
fi
echo "  PASS: --freestanding-gc-pending=%gs:56, --freestanding-in-c-runtime=%gs:60, and join-point gating verified in -S"

$COMPILER --freestanding --no-simd \
    --freestanding-thread-getter="%gs:24" \
    --freestanding-gc-pending="%gs:56" \
    --freestanding-in-c-runtime="%gs:60" \
    build/test-gc-poll-fs.scm -o build/test-gc-poll-fs.o
if ! objdump -d build/test-gc-poll-fs.o | grep -q "cmpl   \$0x0,%gs:0x38"; then
    echo "FAIL: expected cmpl \$0x0,%gs:0x38 in ELF64 object"
    exit 1
fi
if ! objdump -d build/test-gc-poll-fs.o | grep -q "movl   \$0x1,%gs:0x3c"; then
    echo "FAIL: expected movl \$0x1,%gs:0x3c in ELF64 object"
    exit 1
fi
if objdump -r build/test-gc-poll-fs.o | grep -E "(^|[[:space:]])(gc_pending|in_c_runtime)([^a-zA-Z0-9_]|$)"; then
    echo "FAIL: unexpected reloc for legacy gc_pending/in_c_runtime in ELF64 object"
    exit 1
fi
echo "  PASS: ELF64 direct encoder matches segment-relative gc_pending & in_c_runtime"

SCHEME16_FREESTANDING_GC_PENDING="%gs:56" SCHEME16_FREESTANDING_IN_C_RUNTIME="%gs:60" \
    $COMPILER --freestanding --freestanding-thread-getter="%gs:24" build/test-gc-poll-fs.scm > build/test-gc-poll-env.s
if ! grep -q "cmpl \$0, %gs:56" build/test-gc-poll-env.s || ! grep -q "movl \$1, %gs:60" build/test-gc-poll-env.s; then
    echo "FAIL: SCHEME16_FREESTANDING_* env vars not honored"
    exit 1
fi
echo "  PASS: SCHEME16_FREESTANDING_GC_PENDING / IN_C_RUNTIME env vars honored"

echo "=== All Freestanding Thread Getter Tests Passed! ==="

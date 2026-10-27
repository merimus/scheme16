#!/usr/bin/env bash
set -euo pipefail

COMPILER="${COMPILER:-.bin/scheme16}"
OUT_DIR="build"
mkdir -p "$OUT_DIR"

echo "=== Testing Interrupt & Preemption-Safe Reentrancy Warnings ($COMPILER) ==="

# 1. Compile & run runtime test
echo "[1/5] Compiling and running runtime test (test-preemption-runtime.scm)..."
./tools/build_incremental.sh "$COMPILER" --build-app tests/test-preemption-runtime.scm "$OUT_DIR/test-preemption-runtime"
"$OUT_DIR/test-preemption-runtime"

# 2. Test Case A: Critical section directly calling yielding procedure
echo "[2/5] Testing warning on critical-section calling sched-yield..."
cat << 'EOF' > "$OUT_DIR/test_hazard_cs.scm"
(import (scheme base) (scheme16 preemption))
(define (sched-yield) #t)
(define (bad-worker)
  (declare (critical-section))
  (sched-yield))
(bad-worker)
EOF

"$COMPILER" --use-stdlib "$OUT_DIR/test_hazard_cs.scm" -o "$OUT_DIR/test_hazard_cs.o" 2> "$OUT_DIR/test_hazard_cs.err" || true
cat "$OUT_DIR/test_hazard_cs.err"
if grep -q "REENTRANCY HAZARD: procedure 'bad-worker' declared critical-section/no-preempt calls yielding procedure 'sched-yield'" "$OUT_DIR/test_hazard_cs.err"; then
    echo "  -> Found expected critical-section yielding hazard warning!"
else
    echo "  -> ERROR: Missing expected warning in test_hazard_cs.err!"
    exit 1
fi

# 3. Test Case B: Interrupt handler calling preempt-enable!
echo "[3/5] Testing warning on interrupt-handler calling preempt-enable!..."
cat << 'EOF' > "$OUT_DIR/test_hazard_irq.scm"
(import (scheme base) (scheme16 preemption))
(define (preempt-enable!) #t)
(define (bad-timer-tick)
  (declare (interrupt-handler))
  (preempt-enable!))
(bad-timer-tick)
EOF

"$COMPILER" --use-stdlib "$OUT_DIR/test_hazard_irq.scm" -o "$OUT_DIR/test_hazard_irq.o" 2> "$OUT_DIR/test_hazard_irq.err" || true
cat "$OUT_DIR/test_hazard_irq.err"
if grep -q "REENTRANCY HAZARD: interrupt handler 'bad-timer-tick' calls preempt-enable!" "$OUT_DIR/test_hazard_irq.err"; then
    echo "  -> Found expected interrupt-handler preempt-enable! hazard warning!"
else
    echo "  -> ERROR: Missing expected warning in test_hazard_irq.err!"
    exit 1
fi

# 4. Test Case C: Transitive call path verification
echo "[4/5] Testing transitive call chain detection (A -> B -> C -> sched-yield)..."
cat << 'EOF' > "$OUT_DIR/test_hazard_transitive.scm"
(import (scheme base) (scheme16 preemption))
(define (sched-yield) #t)
(define (leaf-yield) (sched-yield))
(define (mid-func) (leaf-yield))
(define (outer-cs)
  (declare (critical-section))
  (mid-func))
(outer-cs)
EOF

"$COMPILER" --use-stdlib "$OUT_DIR/test_hazard_transitive.scm" -o "$OUT_DIR/test_hazard_transitive.o" 2> "$OUT_DIR/test_hazard_transitive.err" || true
cat "$OUT_DIR/test_hazard_transitive.err"
if grep -q "call path: outer-cs -> mid-func -> leaf-yield -> sched-yield" "$OUT_DIR/test_hazard_transitive.err"; then
    echo "  -> Found expected transitive call path in warning!"
else
    echo "  -> ERROR: Missing expected transitive call path in test_hazard_transitive.err!"
    exit 1
fi

# 5. Test Case D: Critical section block macro hazard
echo "[5/5] Testing warning on (critical-section (sched-yield)) block macro..."
cat << 'EOF' > "$OUT_DIR/test_hazard_block.scm"
(import (scheme base) (scheme16 preemption))
(define (sched-yield) #t)
(critical-section
  (sched-yield))
EOF

"$COMPILER" --use-stdlib "$OUT_DIR/test_hazard_block.scm" -o "$OUT_DIR/test_hazard_block.o" 2> "$OUT_DIR/test_hazard_block.err" || true
cat "$OUT_DIR/test_hazard_block.err"
if grep -q "REENTRANCY HAZARD: critical section calls yielding procedure 'sched-yield'" "$OUT_DIR/test_hazard_block.err"; then
    echo "  -> Found expected block critical-section hazard warning!"
else
    echo "  -> ERROR: Missing expected block warning in test_hazard_block.err!"
    exit 1
fi

echo "=== All Interrupt & Preemption-Safe Reentrancy Warning tests PASSED! ==="

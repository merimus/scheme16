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

echo "Testing fatal default + --warn-invariants + no-alloc checks..."
# 2b. Fatal by default on critical-section hazard (must exit non-zero and NOT emit .o)
rm -f "$OUT_DIR/test_hazard_fatal.o"
if "$COMPILER" --use-stdlib "$OUT_DIR/test_hazard_cs.scm" -o "$OUT_DIR/test_hazard_fatal.o" 2> "$OUT_DIR/test_hazard_fatal.err"; then
    echo "  -> ERROR: Expected non-zero exit on invariant violation by default!"
    exit 1
fi
if [ -f "$OUT_DIR/test_hazard_fatal.o" ]; then
    echo "  -> ERROR: Output object file should NOT be emitted on invariant failure!"
    exit 1
fi

# 2c. --warn-invariants downgrades invariant failures to warnings
rm -f "$OUT_DIR/test_hazard_warn.o"
if "$COMPILER" --use-stdlib --warn-invariants "$OUT_DIR/test_hazard_cs.scm" -o "$OUT_DIR/test_hazard_warn.o" 2> "$OUT_DIR/test_hazard_warn.err"; then
    if [ ! -f "$OUT_DIR/test_hazard_warn.o" ]; then
        echo "  -> ERROR: Expected --warn-invariants to emit output object!"
        exit 1
    fi
else
    echo "  -> ERROR: Expected --warn-invariants to exit 0!"
    exit 1
fi

# 6. Test Case E: Transitive no-alloc failure
echo "[6/8] Testing transitive (declare (no-alloc)) hazard failure..."
cat << 'EOF' > "$OUT_DIR/test_hazard_noalloc.scm"
(import (scheme base) (scheme16 preemption))
(define (alloc-leaf x) (cons x '()))
(define (alloc-mid x) (alloc-leaf x))
(define (isr-path x)
  (declare (no-alloc))
  (alloc-mid x))
(isr-path 1)
EOF

rm -f "$OUT_DIR/test_hazard_noalloc.o"
if "$COMPILER" --use-stdlib "$OUT_DIR/test_hazard_noalloc.scm" -o "$OUT_DIR/test_hazard_noalloc.o" 2> "$OUT_DIR/test_hazard_noalloc.err"; then
    echo "  -> ERROR: Expected no-alloc violation to fail compilation!"
    exit 1
fi
cat "$OUT_DIR/test_hazard_noalloc.err"
if grep -q "ALLOCATION HAZARD: procedure 'isr-path' declared no-alloc allocates via 'alloc-leaf'" "$OUT_DIR/test_hazard_noalloc.err" && \
   grep -q "call path: isr-path -> alloc-mid -> alloc-leaf" "$OUT_DIR/test_hazard_noalloc.err" && \
   [ ! -f "$OUT_DIR/test_hazard_noalloc.o" ]; then
    echo "  -> Found expected transitive no-alloc failure + call path!"
else
    echo "  -> ERROR: Missing expected no-alloc diagnostic!"
    exit 1
fi

# 7. Test Case F: Capturing escaping closure inside (without-allocations ...) fails
echo "[7/8] Testing escaping closure hazard inside (without-allocations ...)..."
cat << 'EOF' > "$OUT_DIR/test_hazard_closure.scm"
(import (scheme base) (scheme16 preemption))
(define (apply-cb fn) (fn))
(define (bad-closure n)
  (without-allocations
    (apply-cb (lambda () (+ n 1)))))
(bad-closure 10)
EOF

rm -f "$OUT_DIR/test_hazard_closure.o"
if "$COMPILER" --use-stdlib "$OUT_DIR/test_hazard_closure.scm" -o "$OUT_DIR/test_hazard_closure.o" 2> "$OUT_DIR/test_hazard_closure.err"; then
    echo "  -> ERROR: Expected closure allocation inside without-allocations to fail!"
    exit 1
fi
cat "$OUT_DIR/test_hazard_closure.err"
if grep -q "ALLOCATION HAZARD: without-allocations block in 'bad-closure' allocates directly (escaping closure allocation)" "$OUT_DIR/test_hazard_closure.err"; then
    echo "  -> Found expected escaping closure no-alloc failure!"
else
    echo "  -> ERROR: Missing expected closure no-alloc diagnostic!"
    exit 1
fi

# 8. Test Case G: Clean no-alloc with named-let loop and explicit (allow-alloc ...) succeeds
echo "[8/9] Testing clean no-alloc with named-let loop and (allow-alloc ...) escape hatch..."
cat << 'EOF' > "$OUT_DIR/test_clean_noalloc.scm"
(import (scheme base) (scheme16 preemption))
(define (make-pair-slow x) (cons x '()))
(define (sum-loop n err?)
  (declare (no-alloc))
  (let loop ((i 0) (acc 0))
    (if (%bin< i n)
        (loop (%bin+ i 1) (%bin+ acc i))
        (if err?
            (allow-alloc (make-pair-slow acc))
            acc))))
(sum-loop 5 #f)
EOF

rm -f "$OUT_DIR/test_clean_noalloc.o"
"$COMPILER" --use-stdlib "$OUT_DIR/test_clean_noalloc.scm" -o "$OUT_DIR/test_clean_noalloc.o" 2> "$OUT_DIR/test_clean_noalloc.err"
if [ -s "$OUT_DIR/test_clean_noalloc.err" ]; then
    echo "  -> ERROR: Unexpected invariant diagnostic on clean no-alloc code:"
    cat "$OUT_DIR/test_clean_noalloc.err"
    exit 1
fi

# 9. Test Case H: Sequential without-preemption followed by yielding call must not leak CS state
echo "[9/9] Testing sequential without-preemption followed by sched-yield..."
cat << 'EOF' > "$OUT_DIR/test_seq_preempt.scm"
(import (scheme base) (scheme16 preemption))
(define (sched-yield) #t)
(define (seq-test x)
  (without-preemption (+ x 1))
  (sched-yield))
(seq-test 5)
EOF

rm -f "$OUT_DIR/test_seq_preempt.o"
"$COMPILER" --use-stdlib "$OUT_DIR/test_seq_preempt.scm" -o "$OUT_DIR/test_seq_preempt.o" 2> "$OUT_DIR/test_seq_preempt.err"
if [ -s "$OUT_DIR/test_seq_preempt.err" ]; then
    echo "  -> ERROR: False-positive invariant diagnostic after closed without-preemption block:"
    cat "$OUT_DIR/test_seq_preempt.err"
    exit 1
fi

echo "=== All Interrupt, Preemption & No-Alloc Safety tests PASSED! ==="

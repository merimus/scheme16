#!/usr/bin/env bash
set -euo pipefail

COMPILER="${1:-./build/stage-dev}"
CC="${CC:-clang-19}"
TMPDIR="$(mktemp -d /tmp/scheme16-sep-comp.XXXXXX)"
trap 'rm -rf "$TMPDIR"' EXIT

echo "=== Running Separate Compilation Test Suite (using $COMPILER) ==="

mkdir -p "$TMPDIR/sep"

# 1. Library A: (sep a)
# Tests:
# - Module initialization counter (must run exactly once in a diamond DAG)
# - Mutated module global variables holding heap-allocated pairs (GC root survival)
# - Exported hygienic syntax-rules macro referencing an unexported helper procedure
cat > "$TMPDIR/sep/a.sld" << 'EOF'
(define-library (sep a)
  (export get-init-count
          record-event!
          get-events
          with-a-tag
          make-adder)
  (import (scheme base))
  (begin
    (define init-count 0)
    (define events '())

    (define (internal-wrap tag val)
      (cons tag (cons val '())))

    (define-syntax with-a-tag
      (syntax-rules ()
        ((with-a-tag expr)
         (internal-wrap 'tag-a expr))))

    (define (get-init-count) init-count)

    (define (record-event! ev)
      (set! events (cons ev events)))

    (define (get-events) events)

    (define (make-adder delta)
      (lambda (x) (+ x delta)))

    (set! init-count (+ init-count 1))
    (record-event! 'a-init)))
EOF

# 2. Library B: (sep b) — imports (sep a)
cat > "$TMPDIR/sep/b.sld" << 'EOF'
(define-library (sep b)
  (export transform-b)
  (import (scheme base) (sep a))
  (begin
    (define b-adder (make-adder 100))
    (define (transform-b x)
      (with-a-tag (b-adder x)))
    (record-event! 'b-init)))
EOF

# 3. Library C: (sep c) — also imports (sep a) (completing the diamond DAG)
cat > "$TMPDIR/sep/c.sld" << 'EOF'
(define-library (sep c)
  (export transform-c)
  (import (scheme base) (sep a))
  (begin
    (define c-adder (make-adder 200))
    (define (transform-c x)
      (with-a-tag (c-adder x)))
    (record-event! 'c-init)))
EOF

# 4. Main program — imports (sep a), (sep b), and (sep c)
cat > "$TMPDIR/main.scm" << 'EOF'
(import (scheme base) (scheme write) (sep a) (sep b) (sep c))

(define (run-gc-stress n acc)
  (if (<= n 0)
      acc
      (let ((r1 (transform-b n))
            (r2 (transform-c n)))
        (if (= n 25)
            (collect-garbage 'minor #f)
            (if (= n 10)
                (collect-garbage 'major #f)
                #f))
        (run-gc-stress (- n 1) (cons (cons r1 r2) acc)))))

(let ((stress-res (run-gc-stress 40 '())))
  (display "init-count: ")
  (write (get-init-count))
  (newline)
  (display "events: ")
  (write (get-events))
  (newline)
  (display "b(5): ")
  (write (transform-b 5))
  (newline)
  (display "c(7): ")
  (write (transform-c 7))
  (newline)
  (display "stress-len: ")
  (write (length stress-res))
  (newline))
EOF

echo "  [1/3] Compiling (sep a), (sep b), (sep c) and main.scm via direct ELF64 (.o) + .s16i..."
$COMPILER --compile-lib "$TMPDIR/sep/a.sld" -i "$TMPDIR/a.s16i" --emit-obj "$TMPDIR/a.o"
$COMPILER --compile-lib "$TMPDIR/sep/b.sld" --use-lib "$TMPDIR/a.s16i" -i "$TMPDIR/b.s16i" --emit-obj "$TMPDIR/b.o"
$COMPILER --compile-lib "$TMPDIR/sep/c.sld" --use-lib "$TMPDIR/a.s16i" -i "$TMPDIR/c.s16i" --emit-obj "$TMPDIR/c.o"

# Verify that source files of (sep a), (sep b), (sep c) are NOT needed when compiling main.scm against .s16i!
mv "$TMPDIR/sep" "$TMPDIR/sep_hidden"
$COMPILER --use-lib "$TMPDIR/a.s16i" --use-lib "$TMPDIR/b.s16i" --use-lib "$TMPDIR/c.s16i" "$TMPDIR/main.scm" --emit-obj "$TMPDIR/main.o"
mv "$TMPDIR/sep_hidden" "$TMPDIR/sep"

make -s build/runtime_standalone.o

"$CC" -no-pie -rdynamic -pthread build/runtime_standalone.o "$TMPDIR/a.o" "$TMPDIR/b.o" "$TMPDIR/c.o" "$TMPDIR/main.o" -o "$TMPDIR/app_elf" -ldl -lm

echo "  [2/3] Running linked binary under SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1..."
OUT_ELF="$(SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1 "$TMPDIR/app_elf")"
EXPECTED="init-count: 1
events: (b-init c-init a-init)
b(5): (tag-a 105)
c(7): (tag-a 207)
stress-len: 40"

if [ "$OUT_ELF" != "$EXPECTED" ]; then
  echo "FAIL: ELF64 separate compilation output mismatch!"
  echo "Expected:"
  echo "$EXPECTED"
  echo "Actual:"
  echo "$OUT_ELF"
  exit 1
fi

echo "  [3/3] Testing AT&T assembly (.s) separate compilation backend..."
$COMPILER --compile-lib "$TMPDIR/sep/a.sld" -i "$TMPDIR/a.s16i" > "$TMPDIR/a.s"
$COMPILER --compile-lib "$TMPDIR/sep/b.sld" --use-lib "$TMPDIR/a.s16i" -i "$TMPDIR/b.s16i" > "$TMPDIR/b.s"
$COMPILER --compile-lib "$TMPDIR/sep/c.sld" --use-lib "$TMPDIR/a.s16i" -i "$TMPDIR/c.s16i" > "$TMPDIR/c.s"
$COMPILER --use-lib "$TMPDIR/a.s16i" --use-lib "$TMPDIR/b.s16i" --use-lib "$TMPDIR/c.s16i" "$TMPDIR/main.scm" > "$TMPDIR/main.s"

"$CC" -no-pie -rdynamic -pthread build/runtime_standalone.o "$TMPDIR/a.s" "$TMPDIR/b.s" "$TMPDIR/c.s" "$TMPDIR/main.s" -o "$TMPDIR/app_asm" -ldl -lm
OUT_ASM="$(SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1 "$TMPDIR/app_asm")"

if [ "$OUT_ASM" != "$EXPECTED" ]; then
  echo "FAIL: Assembly (.s) separate compilation output mismatch!"
  echo "Expected:"
  echo "$EXPECTED"
  echo "Actual:"
  echo "$OUT_ASM"
  exit 1
fi

echo "  [4/5] Verifying cross-module inlining (inline-defs in .s16i)..."
if ! grep -q "inline-defs" "$TMPDIR/a.s16i" || ! grep -q "lib_sep_a_get-init-count" "$TMPDIR/a.s16i"; then
  echo "FAIL: Expected inline-defs for lib_sep_a_get-init-count in a.s16i!"
  cat "$TMPDIR/a.s16i"
  exit 1
fi

if [ -f "build/stdlib/libscheme16_stdlib.a" ]; then
  echo "  [5/5] Testing --use-stdlib precompiled standard library archive..."
  $COMPILER --use-stdlib --use-lib "$TMPDIR/a.s16i" --use-lib "$TMPDIR/b.s16i" --use-lib "$TMPDIR/c.s16i" "$TMPDIR/main.scm" -o "$TMPDIR/main_stdlib.o"
  "$CC" -no-pie -rdynamic -pthread build/runtime_standalone.o "$TMPDIR/a.o" "$TMPDIR/b.o" "$TMPDIR/c.o" "$TMPDIR/main_stdlib.o" build/stdlib/libscheme16_stdlib.a -o "$TMPDIR/app_stdlib" -ldl -lm
  OUT_STDLIB="$(SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1 "$TMPDIR/app_stdlib")"
  if [ "$OUT_STDLIB" != "$EXPECTED" ]; then
    echo "FAIL: --use-stdlib separate compilation output mismatch!"
    echo "Expected:"
    echo "$EXPECTED"
    echo "Actual:"
    echo "$OUT_STDLIB"
    exit 1
  fi
fi

echo "=== Separate Compilation Test Suite PASSED! ==="

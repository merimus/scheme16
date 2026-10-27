#!/usr/bin/env bash
set -euo pipefail

COMPILER="${COMPILER:-build/stage-dev}"
RUNTIME_OBJ="${RUNTIME_OBJ:-build/runtime_standalone.o}"
CLANG="${CC:-clang-19}"
OUT_DIR="build"
mkdir -p "$OUT_DIR"

echo "=== Testing Kernel Struct DSL & C Header Generation ($COMPILER) ==="

# 1. Compile test-kernel-struct.scm to binary
echo "[1/3] Compiling tests/test-kernel-struct.scm..."
./tools/build_incremental.sh "$COMPILER" --build-app tests/test-kernel-struct.scm build/test-kernel-struct

# 2. Run the test binary
echo "[2/3] Running build/test-kernel-struct..."
"$OUT_DIR/test-kernel-struct" > "$OUT_DIR/test-kernel-struct.log"
cat "$OUT_DIR/test-kernel-struct.log"

# 3. Extract generated C header and verify with clang-19
echo "[3/3] Verifying generated C header with $CLANG -fsyntax-only..."
sed -n '/--- Generated C Header Start ---/,/--- Generated C Header End ---/{//!p}' "$OUT_DIR/test-kernel-struct.log" > "$OUT_DIR/generated_pcb.h"

$CLANG -Wall -Werror -fsyntax-only "$OUT_DIR/generated_pcb.h"

echo "=== All Kernel Struct DSL & C Layout Verification tests PASSED! ==="

#!/usr/bin/env bash
set -euo pipefail

COMPILER="${1:-./build/stage-dev}"
CC="${CC:-clang-19}"
OUT_DIR="build/stdlib"
mkdir -p "$OUT_DIR"

# Remove stale interfaces before rebuilding so libraries don't self-import stale .s16i
rm -f "$OUT_DIR"/*.s16i "$OUT_DIR"/*.o "$OUT_DIR"/libscheme16_stdlib.a

compile_mod() {
    local sld="$1"
    local name="$2"
    shift 2
    "$COMPILER" --compile-lib "$sld" "$@" \
        -o "$OUT_DIR/${name}.o" \
        --emit-interface "$OUT_DIR/${name}.s16i"
}

# Tier 0: (scheme base)
compile_mod src/scheme/base.sld scheme_base

# Tier 1: Modules depending only on (scheme base) - compiled in parallel
compile_mod src/scheme/char.sld scheme_char --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/cxr.sld scheme_cxr --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/inexact.sld scheme_inexact --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/process-context.sld scheme_process_context --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/time.sld scheme_time --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/case-lambda.sld scheme_case_lambda --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/lazy.sld scheme_lazy --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/srfi/1.sld srfi_1 --use-lib "$OUT_DIR/scheme_base.s16i" &
wait

# Tier 2: Modules depending on Tier 0 + Tier 1 - compiled in parallel
compile_mod src/scheme/write.sld scheme_write \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_char.s16i" \
    --use-lib "$OUT_DIR/scheme_inexact.s16i" &
compile_mod src/scheme/complex.sld scheme_complex \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_inexact.s16i" &
compile_mod src/srfi/69.sld srfi_69 \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_char.s16i" \
    --use-lib "$OUT_DIR/srfi_1.s16i" &
compile_mod src/scheme/read.sld scheme_read \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_char.s16i" \
    --use-lib "$OUT_DIR/scheme_inexact.s16i" &
wait

# Tier 3: Modules depending on Tier 2 - compiled in parallel
compile_mod src/scheme/file.sld scheme_file \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_read.s16i" \
    --use-lib "$OUT_DIR/scheme_write.s16i" &
compile_mod src/scheme16/context.scm scheme16_context \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/srfi_69.s16i" &
wait

# Tier 4: (scheme16 ast-utils)
compile_mod src/scheme16/ast-utils.scm scheme16_ast_utils \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/srfi_69.s16i" \
    --use-lib "$OUT_DIR/scheme16_context.s16i"

ar rcs "$OUT_DIR/libscheme16_stdlib.a" \
    "$OUT_DIR/scheme_base.o" \
    "$OUT_DIR/scheme_write.o" \
    "$OUT_DIR/scheme_char.o" \
    "$OUT_DIR/scheme_cxr.o" \
    "$OUT_DIR/scheme_inexact.o" \
    "$OUT_DIR/scheme_process_context.o" \
    "$OUT_DIR/scheme_time.o" \
    "$OUT_DIR/scheme_case_lambda.o" \
    "$OUT_DIR/scheme_lazy.o" \
    "$OUT_DIR/srfi_1.o" \
    "$OUT_DIR/scheme_complex.o" \
    "$OUT_DIR/srfi_69.o" \
    "$OUT_DIR/scheme16_context.o" \
    "$OUT_DIR/scheme16_ast_utils.o" \
    "$OUT_DIR/scheme_read.o" \
    "$OUT_DIR/scheme_file.o"

if [ -f "build/runtime_standalone.o" ]; then
    ld -r build/runtime_standalone.o --whole-archive "$OUT_DIR/libscheme16_stdlib.a" -o build/runtime_with_stdlib.o
fi

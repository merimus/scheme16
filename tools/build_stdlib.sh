#!/usr/bin/env bash
set -euo pipefail

COMPILER="${1:-.bin/scheme16}"
CC="${CC:-clang-19}"
OUT_DIR="build/stdlib"
CACHE_DIR=".bin/stdlib"
mkdir -p "$OUT_DIR"

export SCHEME16_OLD_GEN_SIZE="${COMPILER_OLD_GEN_SIZE:-2147483648}"
export SCHEME16_MAX_OLD_GEN_SIZE="${COMPILER_MAX_OLD_GEN_SIZE:-8589934592}"
export SCHEME16_NURSERY_SIZE="${COMPILER_NURSERY_SIZE:-536870912}"

# Seed build/stdlib from persistent .bin/stdlib cache if build/ was cleaned
if [ ! -f "$OUT_DIR/libscheme16_stdlib.a" ] && [ -d "$CACHE_DIR" ]; then
    cp -a "$CACHE_DIR"/. "$OUT_DIR"/ 2>/dev/null || true
fi

need_rebuild() {
    local target="$1"
    shift
    if [ ! -f "$target" ]; then
        return 0
    fi
    for dep in "$@"; do
        if [ -f "$dep" ] && [ "$dep" -nt "$target" ]; then
            return 0
        fi
    done
    return 1
}

compile_mod() {
    local sld="$1"
    local name="$2"
    shift 2
    local extra_deps=()
    local use_flags=()
    while [ $# -gt 0 ]; do
        if [ "$1" = "--deps" ]; then
            shift
            extra_deps=("$@")
            break
        else
            use_flags+=("$1")
            shift
        fi
    done

    local obj="$OUT_DIR/${name}.o"
    local iface="$OUT_DIR/${name}.s16i"
    local iface_deps=()
    local i=0
    while [ $i -lt ${#use_flags[@]} ]; do
        if [ "${use_flags[$i]}" = "--use-lib" ]; then
            iface_deps+=("${use_flags[$((i+1))]}")
            i=$((i+2))
        else
            i=$((i+1))
        fi
    done

    if need_rebuild "$obj" "$sld" "${extra_deps[@]}" "${iface_deps[@]}"; then
        echo "[stdlib] Compiling $name ($sld)..."
        rm -f "$iface"
        "$COMPILER" --compile-lib "$sld" "${use_flags[@]}" \
            -o "$obj" \
            --emit-interface "$iface"
    fi
}

# Tier 0: (scheme base)
compile_mod src/scheme/base.sld scheme_base --deps src/scheme/base.scm src/scheme/port.scm

# Tier 1: Modules depending only on (scheme base) - compiled in parallel
compile_mod src/scheme/char.sld scheme_char --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/cxr.sld scheme_cxr --use-lib "$OUT_DIR/scheme_base.s16i" --deps src/scheme/cxr.scm &
compile_mod src/scheme/inexact.sld scheme_inexact --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/process-context.sld scheme_process_context --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/time.sld scheme_time --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/case-lambda.sld scheme_case_lambda --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/lazy.sld scheme_lazy --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/thread.sld scheme_thread --use-lib "$OUT_DIR/scheme_base.s16i" &
compile_mod src/scheme/match.sld scheme_match --use-lib "$OUT_DIR/scheme_base.s16i" --deps src/scheme/match.scm &
compile_mod src/srfi/1.sld srfi_1 --use-lib "$OUT_DIR/scheme_base.s16i" --deps src/srfi/1.scm &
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
    --use-lib "$OUT_DIR/srfi_1.s16i" \
    --deps src/srfi/69.scm &
wait

# Tier 3: (scheme16 context) - depends on srfi_69
compile_mod src/scheme16/context.scm scheme16_context \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/srfi_69.s16i"

# Tier 4: (scheme16 ast-utils) - depends on scheme16_context + scheme_cxr
compile_mod src/scheme16/ast-utils.scm scheme16_ast_utils \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_cxr.s16i" \
    --use-lib "$OUT_DIR/srfi_69.s16i" \
    --use-lib "$OUT_DIR/scheme16_context.s16i"

# Tier 5: (scheme read) - depends on scheme16_ast_utils
compile_mod src/scheme/read.sld scheme_read \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_cxr.s16i" \
    --use-lib "$OUT_DIR/srfi_69.s16i" \
    --use-lib "$OUT_DIR/scheme16_context.s16i" \
    --use-lib "$OUT_DIR/scheme16_ast_utils.s16i" \
    --deps src/scheme/read.scm

# Tier 6: (scheme file) - depends on scheme_read + scheme_write
compile_mod src/scheme/file.sld scheme_file \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_cxr.s16i" \
    --use-lib "$OUT_DIR/scheme_char.s16i" \
    --use-lib "$OUT_DIR/scheme_inexact.s16i" \
    --use-lib "$OUT_DIR/srfi_69.s16i" \
    --use-lib "$OUT_DIR/scheme16_context.s16i" \
    --use-lib "$OUT_DIR/scheme16_ast_utils.s16i" \
    --use-lib "$OUT_DIR/scheme_read.s16i" \
    --use-lib "$OUT_DIR/scheme_write.s16i" \
    --deps src/scheme/file.scm

# Tier 7: (scheme16 compat) - depends on scheme_file + scheme_read + scheme16_ast_utils
compile_mod src/scheme16/compat.scm scheme16_compat \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_cxr.s16i" \
    --use-lib "$OUT_DIR/scheme_char.s16i" \
    --use-lib "$OUT_DIR/scheme_inexact.s16i" \
    --use-lib "$OUT_DIR/srfi_69.s16i" \
    --use-lib "$OUT_DIR/scheme16_context.s16i" \
    --use-lib "$OUT_DIR/scheme16_ast_utils.s16i" \
    --use-lib "$OUT_DIR/scheme_read.s16i" \
    --use-lib "$OUT_DIR/scheme_write.s16i" \
    --use-lib "$OUT_DIR/scheme_file.s16i"

# Tier 8: (srfi 143) - depends on scheme16_compat + scheme_inexact
compile_mod src/srfi/143.sld srfi_143 \
    --use-lib "$OUT_DIR/scheme_base.s16i" \
    --use-lib "$OUT_DIR/scheme_inexact.s16i" \
    --use-lib "$OUT_DIR/scheme16_compat.s16i" \
    --deps src/srfi/143.scm

STDLIB_OBJS=(
    "$OUT_DIR/scheme_base.o"
    "$OUT_DIR/scheme_write.o"
    "$OUT_DIR/scheme_char.o"
    "$OUT_DIR/scheme_cxr.o"
    "$OUT_DIR/scheme_inexact.o"
    "$OUT_DIR/scheme_process_context.o"
    "$OUT_DIR/scheme_time.o"
    "$OUT_DIR/scheme_case_lambda.o"
    "$OUT_DIR/scheme_lazy.o"
    "$OUT_DIR/scheme_thread.o"
    "$OUT_DIR/scheme_match.o"
    "$OUT_DIR/srfi_1.o"
    "$OUT_DIR/scheme_complex.o"
    "$OUT_DIR/srfi_69.o"
    "$OUT_DIR/scheme16_context.o"
    "$OUT_DIR/scheme16_ast_utils.o"
    "$OUT_DIR/scheme_read.o"
    "$OUT_DIR/scheme_file.o"
    "$OUT_DIR/scheme16_compat.o"
    "$OUT_DIR/srfi_143.o"
)

if need_rebuild "$OUT_DIR/libscheme16_stdlib.a" "${STDLIB_OBJS[@]}"; then
    ar rcs "$OUT_DIR/libscheme16_stdlib.a" "${STDLIB_OBJS[@]}"
fi

if [ -f "build/runtime_standalone.o" ]; then
    if need_rebuild "build/runtime_with_stdlib.o" "build/runtime_standalone.o" "$OUT_DIR/libscheme16_stdlib.a"; then
        ld -r build/runtime_standalone.o --whole-archive "$OUT_DIR/libscheme16_stdlib.a" -o build/runtime_with_stdlib.o
    fi
fi

# Persist updated stdlib cache in .bin/stdlib so incremental builds stay warm across make clean
mkdir -p "$CACHE_DIR"
cp -a "$OUT_DIR"/. "$CACHE_DIR"/

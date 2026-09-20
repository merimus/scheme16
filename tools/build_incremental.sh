#!/usr/bin/env bash
set -euo pipefail

COMPILER="${1:-.bin/scheme16}"
CC="${CC:-clang-19}"
CFLAGS="-Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic"
STDLIB_DIR="build/stdlib"
OBJ_DIR="build/compiler-objs"
mkdir -p "$OBJ_DIR"

export SCHEME16_OLD_GEN_SIZE="${COMPILER_OLD_GEN_SIZE:-2147483648}"
export SCHEME16_MAX_OLD_GEN_SIZE="${COMPILER_MAX_OLD_GEN_SIZE:-8589934592}"
export SCHEME16_NURSERY_SIZE="${COMPILER_NURSERY_SIZE:-536870912}"

if [ ! -f "$STDLIB_DIR/libscheme16_stdlib.a" ]; then
    ./tools/build_stdlib.sh "$COMPILER"
fi

# Helper: compile a library module if its source or dependencies are newer than its .o
need_rebuild() {
    local target="$1"
    shift
    if [ ! -f "$target" ]; then
        return 0
    fi
    for dep in "$@"; do
        if [ "$dep" -nt "$target" ]; then
            return 0
        fi
    done
    return 1
}

build_lib() {
    local src="$1"
    local name="$2"
    shift 2
    local extra_deps=()
    local extra_flags=()
    while [ $# -gt 0 ]; do
        if [ "$1" = "--deps" ]; then
            shift
            extra_deps=("$@")
            break
        else
            extra_flags+=("$1")
            shift
        fi
    done
    local obj="$OBJ_DIR/${name}.o"
    local iface="$OBJ_DIR/${name}.s16i"
    if need_rebuild "$obj" "$src" "${extra_deps[@]}"; then
        echo "[stage-dev-inc] Compiling module $name ($src)..."
        "$COMPILER" --use-stdlib "${extra_flags[@]}" --compile-lib "$src" -o "$obj" --emit-interface "$iface"
    fi
}

# Tier 1: Leaf compiler utility libraries
build_lib src/scheme16/constants.scm scheme16_constants &
build_lib src/scheme16/compat.scm scheme16_compat &
build_lib src/scheme16/stats.scm scheme16_stats &
build_lib src/scheme16/primitives.scm scheme16_primitives &
wait

BASE_FLAGS=(
    --use-lib "$OBJ_DIR/scheme16_constants.s16i"
    --use-lib "$OBJ_DIR/scheme16_compat.s16i"
    --use-lib "$OBJ_DIR/scheme16_stats.s16i"
    --use-lib "$OBJ_DIR/scheme16_primitives.s16i"
)

# Tier 2: Core compiler front-end & middle-end passes (compiled in parallel)
build_lib src/scheme16/library.scm scheme16_library "${BASE_FLAGS[@]}" &
build_lib src/macro.scm macro "${BASE_FLAGS[@]}" &
build_lib src/parse.scm parse "${BASE_FLAGS[@]}" &
build_lib src/desugar.scm desugar "${BASE_FLAGS[@]}" &
build_lib src/anf.scm anf "${BASE_FLAGS[@]}" &
build_lib src/analysis.scm analysis "${BASE_FLAGS[@]}" &
build_lib src/box-convert.scm box_convert "${BASE_FLAGS[@]}" &
build_lib src/closure.scm closure "${BASE_FLAGS[@]}" &
build_lib src/contify.scm contify "${BASE_FLAGS[@]}" &
wait

PASS_FLAGS=(
    "${BASE_FLAGS[@]}"
    --use-lib "$OBJ_DIR/scheme16_library.s16i"
    --use-lib "$OBJ_DIR/macro.s16i"
    --use-lib "$OBJ_DIR/parse.s16i"
    --use-lib "$OBJ_DIR/desugar.s16i"
    --use-lib "$OBJ_DIR/anf.s16i"
    --use-lib "$OBJ_DIR/analysis.s16i"
    --use-lib "$OBJ_DIR/box_convert.s16i"
    --use-lib "$OBJ_DIR/closure.s16i"
    --use-lib "$OBJ_DIR/contify.s16i"
)

# Tier 3: Simplify & Codegen
SIMPLIFY_DEPS=(src/simplify.scm $(find src/pass -name "*.scm" 2>/dev/null || true))
CODEGEN_DEPS=(src/codegen.scm $(find src/codegen -name "*.scm" 2>/dev/null || true))

build_lib src/simplify.scm simplify "${PASS_FLAGS[@]}" --deps "${SIMPLIFY_DEPS[@]}" &
build_lib src/codegen.scm codegen "${PASS_FLAGS[@]}" --deps "${CODEGEN_DEPS[@]}" &
wait

build_lib src/pass-manager.scm pass_manager "${PASS_FLAGS[@]}" --use-lib "$OBJ_DIR/simplify.s16i"

ALL_IFACE_FLAGS=(
    "${PASS_FLAGS[@]}"
    --use-lib "$OBJ_DIR/simplify.s16i"
    --use-lib "$OBJ_DIR/pass_manager.s16i"
    --use-lib "$OBJ_DIR/codegen.s16i"
)

ALL_OBJS=(
    "$OBJ_DIR/scheme16_constants.o"
    "$OBJ_DIR/scheme16_compat.o"
    "$OBJ_DIR/scheme16_stats.o"
    "$OBJ_DIR/scheme16_primitives.o"
    "$OBJ_DIR/scheme16_library.o"
    "$OBJ_DIR/macro.o"
    "$OBJ_DIR/parse.o"
    "$OBJ_DIR/desugar.o"
    "$OBJ_DIR/anf.o"
    "$OBJ_DIR/analysis.o"
    "$OBJ_DIR/box_convert.o"
    "$OBJ_DIR/closure.o"
    "$OBJ_DIR/contify.o"
    "$OBJ_DIR/simplify.o"
    "$OBJ_DIR/pass_manager.o"
    "$OBJ_DIR/codegen.o"
)

if need_rebuild "$OBJ_DIR/compile.o" src/compile.scm "${ALL_OBJS[@]}"; then
    echo "[stage-dev-inc] Compiling entry src/compile.scm..."
    "$COMPILER" --use-stdlib "${ALL_IFACE_FLAGS[@]}" src/compile.scm -o "$OBJ_DIR/compile.o"
fi

echo "[stage-dev-inc] Linking build/stage-dev-inc..."
$CC $CFLAGS build/runtime.o "$OBJ_DIR/compile.o" "${ALL_OBJS[@]}" "$STDLIB_DIR/libscheme16_stdlib.a" -o build/stage-dev-inc -ldl -lm
echo "[stage-dev-inc] Built build/stage-dev-inc successfully!"

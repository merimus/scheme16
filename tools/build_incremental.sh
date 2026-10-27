#!/usr/bin/env bash
set -euo pipefail

COMPILER="${1:-.bin/scheme16}"
MODE="${2:-compiler}"
CC="${CC:-clang-19}"
CFLAGS="-Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic"
STDLIB_DIR="build/stdlib"
OBJ_DIR="build/compiler-objs"
CACHE_DIR=".bin/compiler-objs"
mkdir -p "$OBJ_DIR"

export SCHEME16_OLD_GEN_SIZE="${COMPILER_OLD_GEN_SIZE:-2147483648}"
export SCHEME16_MAX_OLD_GEN_SIZE="${COMPILER_MAX_OLD_GEN_SIZE:-8589934592}"
export SCHEME16_NURSERY_SIZE="${COMPILER_NURSERY_SIZE:-536870912}"

# Ensure precompiled stdlib is up-to-date
./tools/build_stdlib.sh "$COMPILER"

# Seed build/compiler-objs from persistent .bin/compiler-objs cache if build/ was cleaned
if [ ! -f "$OBJ_DIR/compile.o" ] && [ -d "$CACHE_DIR" ]; then
    cp -a "$CACHE_DIR"/. "$OBJ_DIR"/ 2>/dev/null || true
    # Remove legacy duplicate scheme16_compat.o if present (now in libscheme16_stdlib.a)
    rm -f "$OBJ_DIR/scheme16_compat.o" "$OBJ_DIR/scheme16_compat.s16i"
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
    if need_rebuild "$obj" "$src" "$STDLIB_DIR/libscheme16_stdlib.a" "${extra_deps[@]}"; then
        echo "[inc] Compiling module $name ($src)..."
        rm -f "$iface"
        "$COMPILER" --use-stdlib "${extra_flags[@]}" --compile-lib "$src" -o "$obj" --emit-interface "$iface"
    fi
}

# Tier 1: Leaf compiler utility libraries
build_lib src/scheme16/thread-offsets.scm scheme16_thread_offsets &
build_lib src/scheme16/kernel-struct.scm scheme16_kernel_struct &
build_lib src/scheme16/preemption-check.scm scheme16_preemption_check &
build_lib src/scheme16/stats.scm scheme16_stats &
build_lib src/scheme16/primitives.scm scheme16_primitives &
wait

build_lib src/scheme16/constants.scm scheme16_constants --use-lib "$OBJ_DIR/scheme16_thread_offsets.s16i" --deps "$OBJ_DIR/scheme16_thread_offsets.o"

BASE_FLAGS=(
    --use-lib "$OBJ_DIR/scheme16_thread_offsets.s16i"
    --use-lib "$OBJ_DIR/scheme16_kernel_struct.s16i"
    --use-lib "$OBJ_DIR/scheme16_preemption_check.s16i"
    --use-lib "$OBJ_DIR/scheme16_constants.s16i"
    --use-lib "$OBJ_DIR/scheme16_stats.s16i"
    --use-lib "$OBJ_DIR/scheme16_primitives.s16i"
)

# Tier 2: Core compiler front-end & middle-end passes (compiled in parallel)
build_lib src/scheme16/library.scm scheme16_library "${BASE_FLAGS[@]}" &
build_lib src/macro.scm macro "${BASE_FLAGS[@]}" &
build_lib src/parse.scm parse "${BASE_FLAGS[@]}" &
build_lib src/anf.scm anf "${BASE_FLAGS[@]}" &
build_lib src/analysis.scm analysis "${BASE_FLAGS[@]}" &
build_lib src/box-convert.scm box_convert "${BASE_FLAGS[@]}" &
build_lib src/closure.scm closure "${BASE_FLAGS[@]}" &
build_lib src/contify.scm contify "${BASE_FLAGS[@]}" &
wait

# desugar imports (parse), so build it with parse.s16i after parse finishes
build_lib src/desugar.scm desugar "${BASE_FLAGS[@]}" --use-lib "$OBJ_DIR/parse.s16i" --deps src/scheme16/foreign.scm "$OBJ_DIR/parse.o"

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

PASS_OBJS=(
    "$OBJ_DIR/scheme16_thread_offsets.o"
    "$OBJ_DIR/scheme16_kernel_struct.o"
    "$OBJ_DIR/scheme16_preemption_check.o"
    "$OBJ_DIR/scheme16_constants.o"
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
)

# Tier 3: Simplify & Codegen
SIMPLIFY_DEPS=(src/simplify.scm src/type-inference.scm "${PASS_OBJS[@]}" $(find src/pass -name "*.scm" 2>/dev/null || true))
CODEGEN_DEPS=(src/codegen.scm src/type-inference.scm "${PASS_OBJS[@]}" $(find src/codegen -name "*.scm" 2>/dev/null || true))
PASS_MANAGER_DEPS=(src/escape-analysis.scm src/scalar-replacement.scm src/licm.scm src/loop-unroll.scm "$OBJ_DIR/simplify.o" "${PASS_OBJS[@]}" $(find src/pass -name "*.scm" 2>/dev/null || true))

build_lib src/simplify.scm simplify "${PASS_FLAGS[@]}" --deps "${SIMPLIFY_DEPS[@]}" &
build_lib src/codegen.scm codegen "${PASS_FLAGS[@]}" --deps "${CODEGEN_DEPS[@]}" &
wait

build_lib src/pass-manager.scm pass_manager "${PASS_FLAGS[@]}" --use-lib "$OBJ_DIR/simplify.s16i" --deps "${PASS_MANAGER_DEPS[@]}"

PRE_JIT_FLAGS=(
    "${PASS_FLAGS[@]}"
    --use-lib "$OBJ_DIR/simplify.s16i"
    --use-lib "$OBJ_DIR/pass_manager.s16i"
    --use-lib "$OBJ_DIR/codegen.s16i"
)

build_lib src/codegen/jit.scm codegen_jit "${PRE_JIT_FLAGS[@]}" --deps "${CODEGEN_DEPS[@]}" "$OBJ_DIR/pass_manager.o" "$OBJ_DIR/codegen.o"

ALL_IFACE_FLAGS=(
    "${PRE_JIT_FLAGS[@]}"
    --use-lib "$OBJ_DIR/codegen_jit.s16i"
)

ALL_OBJS=(
    "$OBJ_DIR/scheme16_thread_offsets.o"
    "$OBJ_DIR/scheme16_kernel_struct.o"
    "$OBJ_DIR/scheme16_preemption_check.o"
    "$OBJ_DIR/scheme16_constants.o"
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
    "$OBJ_DIR/codegen_jit.o"
)

if [ "$MODE" = "--build-app" ]; then
    APP_SRC="$3"
    APP_OUT="$4"
    APP_NAME="$(basename "$APP_SRC" .scm)"
    APP_OBJ="$OBJ_DIR/${APP_NAME}.o"

    if need_rebuild "$APP_OBJ" "$APP_SRC" "${ALL_OBJS[@]}"; then
        echo "[inc] Compiling application $APP_SRC..."
        "$COMPILER" --use-stdlib "${ALL_IFACE_FLAGS[@]}" "$APP_SRC" -o "$APP_OBJ"
    fi

    if need_rebuild "$APP_OUT" "$APP_OBJ" build/runtime_standalone.o "${ALL_OBJS[@]}" "$STDLIB_DIR/libscheme16_stdlib.a"; then
        echo "[inc] Linking $APP_OUT..."
        $CC $CFLAGS build/runtime_standalone.o "$APP_OBJ" "${ALL_OBJS[@]}" "$STDLIB_DIR/libscheme16_stdlib.a" -o "$APP_OUT" -ldl -lm
    fi
elif [ "$MODE" = "--verify" ]; then
    echo "[inc] Verifying $COMPILER by compiling src/compile.scm -> $OBJ_DIR/compile_verify.o..."
    "$COMPILER" --use-stdlib "${ALL_IFACE_FLAGS[@]}" src/compile.scm -o "$OBJ_DIR/compile_verify.o"
    if cmp -s "$OBJ_DIR/compile.o" "$OBJ_DIR/compile_verify.o"; then
        echo "[inc] Fixed-point ELF object equivalence verified (compile.o == compile_verify.o)."
    else
        echo "[inc] Stage-1/Stage-2 ELF object updated by compiler changes; verifying stage-2 self-consistency..."
        cp "$OBJ_DIR/compile_verify.o" "$OBJ_DIR/compile.o"
        $CC $CFLAGS build/runtime.o "$OBJ_DIR/compile.o" "${ALL_OBJS[@]}" "$STDLIB_DIR/libscheme16_stdlib.a" -o build/stage-dev2 -ldl -lm
        ./build/stage-dev2 --use-stdlib "${ALL_IFACE_FLAGS[@]}" src/compile.scm -o "$OBJ_DIR/compile_verify2.o"
        cmp -s "$OBJ_DIR/compile_verify.o" "$OBJ_DIR/compile_verify2.o"
        cp build/stage-dev2 build/stage-dev
        echo "[inc] 2-stage ELF object fixed-point equivalence verified."
    fi
    rm -f "$OBJ_DIR/compile_verify.o" "$OBJ_DIR/compile_verify2.o"
else
    TARGET_BIN="${2:-build/stage-dev}"
    if need_rebuild "$OBJ_DIR/compile.o" src/compile.scm "${ALL_OBJS[@]}"; then
        echo "[inc] Compiling entry src/compile.scm..."
        "$COMPILER" --use-stdlib "${ALL_IFACE_FLAGS[@]}" src/compile.scm -o "$OBJ_DIR/compile.o"
    fi

    if need_rebuild "$TARGET_BIN" "$OBJ_DIR/compile.o" build/runtime.o "${ALL_OBJS[@]}" "$STDLIB_DIR/libscheme16_stdlib.a"; then
        echo "[inc] Linking $TARGET_BIN..."
        $CC $CFLAGS build/runtime.o "$OBJ_DIR/compile.o" "${ALL_OBJS[@]}" "$STDLIB_DIR/libscheme16_stdlib.a" -o "$TARGET_BIN" -ldl -lm
    fi
fi

# Persist updated compiler objects cache in .bin/compiler-objs
mkdir -p "$CACHE_DIR"
cp -a "$OBJ_DIR"/. "$CACHE_DIR"/

#!/usr/bin/env bash
set -euo pipefail

COMPILER="${COMPILER:-.bin/scheme16}"
CC="${CC:-clang-19}"
CFLAGS="-Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic"
OUT_DIR="build/diag_tests"
mkdir -p "$OUT_DIR"

FAILURES=0

check_expect_fail() {
    local name="$1"
    local file="$2"
    local pattern="$3"
    shift 3
    local stdout_f="$OUT_DIR/${name}.stdout"
    local stderr_f="$OUT_DIR/${name}.stderr"

    set +e
    "$COMPILER" "$@" "$file" -S "$OUT_DIR/${name}.s" >"$stdout_f" 2>"$stderr_f"
    local rc=$?
    set -e

    if [ "$rc" -eq 0 ]; then
        echo "FAIL [$name]: expected non-zero exit code, got 0"
        FAILURES=$((FAILURES + 1))
        return
    fi
    if [ -s "$stdout_f" ]; then
        echo "FAIL [$name]: expected empty stdout on error, got:"
        cat "$stdout_f"
        FAILURES=$((FAILURES + 1))
    fi
    if [ -f "$OUT_DIR/${name}.s" ]; then
        echo "FAIL [$name]: partial assembly file '$OUT_DIR/${name}.s' should not remain after error"
        FAILURES=$((FAILURES + 1))
    fi
    if grep -qE "$pattern" "$stderr_f"; then
        echo "PASS [$name]"
    else
        echo "FAIL [$name]: stderr did not match /$pattern/; got stderr:"
        cat "$stderr_f"
        FAILURES=$((FAILURES + 1))
    fi
}

echo "=== Running Scheme16 Diagnostics & CLI (-S) Tests ($COMPILER) ==="

# 1. Runtime (error ...) writes to stderr and nothing to stdout
cat > "$OUT_DIR/rt_err.scm" << 'EOF'
(error "boom_diag_msg" 42)
EOF
if "$COMPILER" "$OUT_DIR/rt_err.scm" -o "$OUT_DIR/rt_err.o" >"$OUT_DIR/rt_comp.out" 2>"$OUT_DIR/rt_comp.err" && \
   "$CC" $CFLAGS build/runtime_standalone.o "$OUT_DIR/rt_err.o" build/stdlib/libscheme16_stdlib.a -o "$OUT_DIR/rt_err" -ldl -lm 2>"$OUT_DIR/rt_link.err"; then
    set +e
    "$OUT_DIR/rt_err" >"$OUT_DIR/rt_run.out" 2>"$OUT_DIR/rt_run.err"
    RT_RC=$?
    set -e
    if [ "$RT_RC" -eq 0 ]; then
        echo "FAIL [runtime-error-stderr]: expected non-zero exit code, got 0"
        FAILURES=$((FAILURES + 1))
    elif [ -s "$OUT_DIR/rt_run.out" ]; then
        echo "FAIL [runtime-error-stderr]: stdout was non-empty:"
        cat "$OUT_DIR/rt_run.out"
        FAILURES=$((FAILURES + 1))
    elif grep -q "boom_diag_msg" "$OUT_DIR/rt_run.err"; then
        echo "PASS [runtime-error-stderr]"
    else
        echo "FAIL [runtime-error-stderr]: stderr missing message; got:"
        cat "$OUT_DIR/rt_run.err"
        FAILURES=$((FAILURES + 1))
    fi
else
    echo "FAIL [runtime-error-stderr]: compile/link failed"
    cat "$OUT_DIR/rt_comp.err" "$OUT_DIR/rt_link.err" || true
    FAILURES=$((FAILURES + 1))
fi

# 2. -S / --emit-asm writes assembly to file and keeps stdout empty
cat > "$OUT_DIR/asm_ok.scm" << 'EOF'
(define (add1 x) (+ x 1))
(add1 41)
EOF
rm -f "$OUT_DIR/asm_ok.s"
if "$COMPILER" -S "$OUT_DIR/asm_ok.s" "$OUT_DIR/asm_ok.scm" >"$OUT_DIR/asm_ok.stdout" 2>"$OUT_DIR/asm_ok.stderr"; then
    if [ -s "$OUT_DIR/asm_ok.stdout" ]; then
        echo "FAIL [emit-asm-S]: expected empty stdout with -S, got:"
        cat "$OUT_DIR/asm_ok.stdout"
        FAILURES=$((FAILURES + 1))
    elif [ -s "$OUT_DIR/asm_ok.s" ] && grep -q "scheme_entry" "$OUT_DIR/asm_ok.s"; then
        echo "PASS [emit-asm-S]"
    else
        echo "FAIL [emit-asm-S]: output assembly missing or invalid"
        FAILURES=$((FAILURES + 1))
    fi
else
    echo "FAIL [emit-asm-S]: -S invocation failed:"
    cat "$OUT_DIR/asm_ok.stdout" "$OUT_DIR/asm_ok.stderr"
    FAILURES=$((FAILURES + 1))
fi

# 3. Reader unexpected closing delimiter reports file:line:col on stderr
cat > "$OUT_DIR/bad_delim.scm" << 'EOF'
(define x 1)

  )
EOF
rm -f "$OUT_DIR/bad_delim.s"
check_expect_fail "reader-unexpected-delim-loc" "$OUT_DIR/bad_delim.scm" "bad_delim\.scm:3:[0-9]+:.*unexpected closing delimiter"

# 4. Reader EOF inside a list reports opening file:line:col on stderr
cat > "$OUT_DIR/bad_eof.scm" << 'EOF'
(define x 1)
  (define y
    (+ 1 2)
EOF
rm -f "$OUT_DIR/bad_eof.s"
check_expect_fail "reader-eof-list-loc" "$OUT_DIR/bad_eof.scm" "bad_eof\.scm:2:[0-9]+:.*EOF inside a list"

# 5. Nested include preserves parent filename for subsequent reader errors
cat > "$OUT_DIR/inc_child.scm" << 'EOF'
(define child-val 123)
EOF
cat > "$OUT_DIR/inc_parent.scm" << 'EOF'
(include "inc_child.scm")
(define ok (+ child-val 1))
  ]
EOF
rm -f "$OUT_DIR/inc_parent.s"
check_expect_fail "reader-nested-include-parent-loc" "$OUT_DIR/inc_parent.scm" "inc_parent\.scm:3:[0-9]+:.*unexpected closing delimiter"

# 6. Macro pattern mismatch reports source location and un-renamed macro form
cat > "$OUT_DIR/bad_macro.scm" << 'EOF'
(define-syntax pair-only
  (syntax-rules ()
    ((pair-only a b) (+ a b))))
(define (caller)
  (pair-only 1 2 3))
(caller)
EOF
rm -f "$OUT_DIR/bad_macro.s"
check_expect_fail "macro-no-match-loc" "$OUT_DIR/bad_macro.scm" "bad_macro\.scm:5:[0-9]+.*pair-only"

# 7. --freestanding fails compile-time on undefined global symbol
cat > "$OUT_DIR/bad_global.scm" << 'EOF'
(define (foo x) (+ x undefined-kernel-helper))
(foo 1)
EOF
rm -f "$OUT_DIR/bad_global.s"
check_expect_fail "freestanding-undefined-global" "$OUT_DIR/bad_global.scm" "undefined-kernel-helper" --freestanding

echo "=== Diagnostics tests finished with $FAILURES failure(s) ==="
exit "$FAILURES"

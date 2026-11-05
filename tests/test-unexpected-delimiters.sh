#!/usr/bin/env bash
set -e

echo "=== Running Unexpected Closing Delimiter Test Suite ==="

COMPILER=${COMPILER:-./build/stage-dev}
CC=${CC:-clang-19}
TEST_TMP_DIR="build/test_delims_tmp"
mkdir -p "$TEST_TMP_DIR"

cleanup() {
    rm -rf "$TEST_TMP_DIR"
}
trap cleanup EXIT

# Helper to run a test expecting failure with "unexpected closing delimiter"
# Arguments: $1 = description, $2 = input content, $3 = mode (file|stdin)
assert_delimiter_error() {
    local desc="$1"
    local input="$2"
    local mode="$3"
    local out_file="$TEST_TMP_DIR/output.txt"
    local scm_file="$TEST_TMP_DIR/test_case.scm"

    echo -n "  Testing $desc... "

    local exit_code=0
    if [ "$mode" = "file" ]; then
        printf "%s\n" "$input" > "$scm_file"
        # Run with a 3s timeout to catch infinite loops
        timeout 3s "$COMPILER" "$scm_file" > "$out_file" 2>&1 || exit_code=$?
    else
        # Run via stdin
        printf "%s\n" "$input" | timeout 3s "$COMPILER" > "$out_file" 2>&1 || exit_code=$?
    fi

    # Check for timeout (124 or 137) or crash (139)
    if [ $exit_code -eq 124 ] || [ $exit_code -eq 137 ]; then
        echo "FAIL (timed out / infinite loop)"
        return 1
    elif [ $exit_code -eq 139 ]; then
        echo "FAIL (SIGSEGV / crashed due to stack overflow or OOM)"
        return 1
    elif [ $exit_code -eq 0 ]; then
        echo "FAIL (compiler succeeded unexpectedly with exit code 0)"
        return 1
    fi

    # Check that error output contains the expected message
    if grep -q "unexpected closing delimiter" "$out_file"; then
        echo "PASS (clean error: $exit_code, message verified)"
        return 0
    else
        echo "FAIL (exited with $exit_code but missing 'unexpected closing delimiter')"
        cat "$out_file"
        return 1
    fi
}

# Helper to run a test expecting successful compilation and execution
assert_compile_success() {
    local desc="$1"
    local input="$2"
    local expected="$3"
    local bin_file="$TEST_TMP_DIR/test_succ"
    local s_file="$TEST_TMP_DIR/test_succ.s"

    echo -n "  Testing valid syntax: $desc... "

    if ! printf "%s\n" "$input" | "$COMPILER" > "$s_file" 2> "$TEST_TMP_DIR/err.txt"; then
        echo "FAIL (compilation failed)"
        cat "$TEST_TMP_DIR/err.txt"
        return 1
    fi

    if ! $CC -Wall -gdwarf-5 -g -pthread -no-pie -rdynamic build/runtime.o "$s_file" -o "$bin_file" -ldl -lm > /dev/null 2>&1; then
        echo "FAIL (linking failed)"
        return 1
    fi

    local out
    out=$("$bin_file")
    if [ "$out" = "$expected" ]; then
        echo "PASS (output: $out)"
        return 0
    else
        echo "FAIL (expected '$expected', got '$out')"
        return 1
    fi
}

FAILED=0

echo "--- 1. Compile-Time Error Tests (Files & Stdin) ---"
# 1. Top-level extra closing parenthesis in file
assert_delimiter_error "extra ')' at top level in file" ")" "file" || FAILED=1

# 2. Top-level extra closing bracket in file
assert_delimiter_error "extra ']' at top level in file" "]" "file" || FAILED=1

# 3. Valid form followed by extra ')' in file
assert_delimiter_error "valid form followed by ')' in file" "(+ 1 2) )" "file" || FAILED=1

# 4. Valid form followed by extra ']' in file
assert_delimiter_error "valid form followed by ']' in file" "(+ 1 2) ]" "file" || FAILED=1

# 5. Top-level extra closing parenthesis via stdin
assert_delimiter_error "extra ')' at top level via stdin" ")" "stdin" || FAILED=1

# 6. Top-level extra closing bracket via stdin
assert_delimiter_error "extra ']' at top level via stdin" "]" "stdin" || FAILED=1

# 7. Mismatched bracket inside list in file: (1 2 3]
assert_delimiter_error "mismatched delimiter (1 2 3] in file" "(1 2 3]" "file" || FAILED=1

# 8. Mismatched parenthesis inside list in file: [1 2 3)
assert_delimiter_error "mismatched delimiter [1 2 3) in file" "[1 2 3)" "file" || FAILED=1

# 9. Mismatched bracket inside list via stdin: (1 2 3]
assert_delimiter_error "mismatched delimiter (1 2 3] via stdin" "(1 2 3]" "stdin" || FAILED=1

# 10. Mismatched parenthesis inside list via stdin: [1 2 3)
assert_delimiter_error "mismatched delimiter [1 2 3) via stdin" "[1 2 3)" "stdin" || FAILED=1

echo "--- 2. Valid Syntax Delimiter Regression Tests ---"
# 11. Normal parenthesized list
assert_compile_success "list with parentheses" "(car '(10 20))" "10" || FAILED=1

# 12. Bracketed list
assert_compile_success "list with brackets" "[car [list 30 40]]" "30" || FAILED=1

# 13. Character literal for closing parenthesis
assert_compile_success "character literal #\\)" "(char->integer #\\))" "41" || FAILED=1

# 14. Character literal for closing bracket
assert_compile_success "character literal #\\]" "(char->integer #\\])" "93" || FAILED=1

# 15. String literal containing closing delimiters
assert_compile_success "string literal containing delimiters" '(string-length "hello) ] world")' "14" || FAILED=1

# 16. Vector literal containing closing parenthesis
assert_compile_success "vector literal" "(vector-ref #(10 20 30) 1)" "20" || FAILED=1

if [ $FAILED -ne 0 ]; then
    echo "=== Some unexpected closing delimiter tests FAILED ==="
    exit 1
fi

echo "=== All unexpected closing delimiter tests PASSED! ==="
exit 0

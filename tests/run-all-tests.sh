#!/bin/bash

# Scheme16 Test Aggregator and Summary Generator

# Define ANSI colors
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m' # No Color
BOLD='\033[1m'

# Track statuses
STATUS_HOST_E2E="FAILED"
STATUS_BOOT_E2E="FAILED"
STATUS_CHIBI="FAILED"
STATUS_REPL="FAILED"
STATUS_GC_TYPE="FAILED"

FAILED_ANY=0

echo "=================================================="
echo "Starting Scheme16 Integrated Test Suite Pipeline..."
echo "=================================================="

# 1. Host E2E Tests
echo ""
echo -e "${BOLD}--- [1/5] Running E2E tests on Host Compiler ---${NC}"
if ./tests/run-e2e.sh; then
    STATUS_HOST_E2E="PASSED"
else
    FAILED_ANY=1
fi

# 2. Bootstrapped E2E Tests
echo ""
echo -e "${BOLD}--- [2/5] Running E2E tests on Bootstrapped Compiler ---${NC}"
if ./tests/run-e2e-bootstrapped.sh; then
    STATUS_BOOT_E2E="PASSED"
else
    FAILED_ANY=1
fi

# 3. R7RS Chibi Compliance Tests
echo ""
echo -e "${BOLD}--- [3/5] Running R7RS Chibi Compliance test suites ---${NC}"
if ./tests/run-chibi-tests.sh; then
    STATUS_CHIBI="PASSED"
else
    FAILED_ANY=1
fi

# 4. Native JIT REPL Tests
echo ""
echo -e "${BOLD}--- [4/5] Running E2E tests on Native JIT REPL ---${NC}"
if python3 tests/run-repl-tests.py; then
    STATUS_REPL="PASSED"
else
    FAILED_ANY=1
fi

# 5. GC Object Type Valgrind Tests
echo ""
echo -e "${BOLD}--- [5/5] Running GC Object Type Valgrind Tests ---${NC}"
if ./tests/run-gc-type-test.sh; then
    STATUS_GC_TYPE="PASSED"
else
    FAILED_ANY=1
fi

# Print Final Summary Block
echo ""
echo "=================================================="
echo -e "                ${BOLD}TESTING SUMMARY${NC}"
echo "=================================================="

print_status() {
    local name=$1
    local status=$2
    if [ "$status" = "PASSED" ]; then
        printf "%-35s [  ${GREEN}PASSED${NC}  ]\n" "$name"
    else
        printf "%-35s [  ${RED}FAILED${NC}  ]\n" "$name"
    fi
}

print_status "1. Host E2E Tests" "$STATUS_HOST_E2E"
print_status "2. Bootstrapped E2E Tests" "$STATUS_BOOT_E2E"
print_status "3. R7RS Chibi Compliance Tests" "$STATUS_CHIBI"
print_status "4. Native JIT REPL Tests" "$STATUS_REPL"
print_status "5. GC Type Valgrind Tests" "$STATUS_GC_TYPE"

echo "=================================================="
if [ $FAILED_ANY -eq 0 ]; then
    echo -e "${GREEN}${BOLD}OVERALL STATUS: SUCCESS (All test suites passed)${NC}"
    exit 0
else
    echo -e "${RED}${BOLD}OVERALL STATUS: FAILURE (Some test suites failed)${NC}"
    exit 1
fi

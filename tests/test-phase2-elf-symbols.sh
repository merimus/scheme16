#!/bin/bash
set -e

echo "--- Testing Phase 2 ELF Function Symbol Directives ---"

# Compile test program with lambdas using stage3
SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 ./build/stage3 tests/test-threads.scm > build/test-elf.s
${CC:-clang-19} -Wall -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime.o build/test-elf.s -o build/test-elf -ldl -lm

# Verify scheme_entry ELF function symbol
if nm -S build/test-elf | grep -q "scheme_entry"; then
    echo "PASS: scheme_entry symbol present in ELF symbol table"
else
    echo "FAIL: scheme_entry symbol missing from ELF symbol table"
    exit 1
fi

# Verify procedure symbols with size in bytes
FUNC_COUNT=$(nm -S build/test-elf | grep -E " g(16_)?[0-9]+" | wc -l)
if [ "$FUNC_COUNT" -gt 0 ]; then
    echo "PASS: Found $FUNC_COUNT ELF @function procedure symbols"
else
    echo "FAIL: No ELF procedure symbols found in build/test-elf"
    exit 1
fi

echo "All Phase 2 ELF Function Symbol verification checks passed!"

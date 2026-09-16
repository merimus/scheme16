#!/usr/bin/env bash
set -e

echo "=== Running Native x86-64 Assembler & ELF64 Object Emitter Test Suite ==="

COMPILER=${COMPILER:-./build/stage-dev}
CC=${CC:-clang-19}
RUNTIME_OBJ=${RUNTIME_OBJ:-build/runtime_standalone.o}

echo "[1/5] Running x86-64 Instruction Encoder Unit Tests (Host gosh)..."
gosh -Isrc tests/test-x86-64-encode.scm

echo "[2/5] Running ELF64 Relocatable Object (.o) Generation Test (Host gosh)..."
gosh -Isrc tests/test-elf64-object.scm
cat << 'EOF' > build/test-native-elf-main.c
#include <stdio.h>
#include <assert.h>
extern long native_add_42(long x);
int main(void) {
    long res = native_add_42(100);
    if (res != 142) {
        fprintf(stderr, "FAIL: expected 142, got %ld\n", res);
        return 1;
    }
    printf("PASS: native_add_42(100) == %ld\n", res);
    return 0;
}
EOF
$CC build/test-native-elf-main.c build/test-native-elf.o -o build/test-native-elf
./build/test-native-elf

echo "[3/5] Compiling and Running Native Assembler Unit Tests via Native Compiler ($COMPILER)..."
$COMPILER tests/test-x86-64-encode.scm > build/test-x86-64-encode.s
$CC -gdwarf-5 -g -O2 -fno-omit-frame-pointer -no-pie $RUNTIME_OBJ build/test-x86-64-encode.s -o build/test-x86-64-encode -ldl -lm
./build/test-x86-64-encode

$COMPILER tests/test-elf64-object.scm > build/test-elf64-object.s
$CC -gdwarf-5 -g -O2 -fno-omit-frame-pointer -no-pie $RUNTIME_OBJ build/test-elf64-object.s -o build/test-elf64-object -ldl -lm
./build/test-elf64-object
$CC build/test-native-elf-main.c build/test-native-elf.o -o build/test-native-elf-native
./build/test-native-elf-native

echo "[4/5] Compiling Scheme Program Directly to ELF64 Object via --emit-obj ($COMPILER)..."
$COMPILER --emit-obj build/test-dwarf5-native.o tests/test-dwarf5.scm
$CC -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic $RUNTIME_OBJ build/test-dwarf5-native.o -o build/test-dwarf5-native -ldl -lm
OUT=$(./build/test-dwarf5-native)
if [ "$OUT" != "15" ]; then
    echo "FAIL: Expected output 15 from native ELF64 binary, got '$OUT'"
    exit 1
fi
echo "PASS: Direct ELF64 binary executed cleanly with output: $OUT"

echo "[5/5] Verifying Binary DWARF 5 & GDB Source Stepping on --emit-obj Binary..."
if ! readelf --debug-dump=info build/test-dwarf5-native | grep -q "Version:.*5"; then
    echo "FAIL: DWARF Version 5 missing from native .debug_info"
    exit 1
fi
if ! readelf --debug-dump=info build/test-dwarf5-native | grep -q "inner-step"; then
    echo "FAIL: Subprogram DIE for inner-step missing from native .debug_info"
    exit 1
fi
GDB_STEP_OUT=$(gdb -batch -ex "b outer-step" -ex "r" -ex "step" -ex "info args" -ex "p x" -ex "p y" build/test-dwarf5-native)
if echo "$GDB_STEP_OUT" | grep -q "inner-step" && \
   echo "$GDB_STEP_OUT" | grep -q "x = 19" && \
   echo "$GDB_STEP_OUT" | grep -q "y = 19"; then
    echo "PASS: GDB source stepping into inner-step and formal parameter inspection (x, y) verified on --emit-obj binary"
else
    echo "FAIL: GDB stepping or parameter inspection failed on --emit-obj binary"
    echo "$GDB_STEP_OUT"
    exit 1
fi

echo "[6/7] Executing Scheme Program Directly in Memory via --jit ($COMPILER)..."
JIT_OUT=$($COMPILER --jit tests/test-dwarf5.scm)
if [ "$JIT_OUT" != "15" ]; then
    echo "FAIL: Expected output 15 from --jit execution, got '$JIT_OUT'"
    exit 1
fi
echo "PASS: --jit in-memory execution completed cleanly with output: $JIT_OUT"

echo "[7/7] Compiling and Running In-Memory JIT Engine Test Suite (tests/test-jit.scm)..."
SCHEME16_OLD_GEN_SIZE=2147483648 SCHEME16_MAX_OLD_GEN_SIZE=8589934592 SCHEME16_NURSERY_SIZE=536870912 $COMPILER tests/test-jit.scm > build/test-jit.s
$CC -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic $RUNTIME_OBJ build/test-jit.s -o build/test-jit -ldl -lm
SCHEME16_OLD_GEN_SIZE=2147483648 SCHEME16_MAX_OLD_GEN_SIZE=8589934592 SCHEME16_NURSERY_SIZE=536870912 ./build/test-jit

echo "=== ALL NATIVE ASSEMBLER, ELF64 & JIT TESTS PASSED! ==="

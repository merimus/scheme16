#!/bin/bash
set -e

echo "=== Testing DWARF 5 Debug Information and Source Stepping ==="

COMPILER=${COMPILER:-./build/stage-dev}
RUNTIME_OBJ=${RUNTIME_OBJ:-build/runtime_standalone.o}

# 1. Compile tests/test-dwarf5.scm
echo "Compiling tests/test-dwarf5.scm with $COMPILER..."
SCHEME16_INLINE_LIMIT=0 $COMPILER --use-stdlib tests/test-dwarf5.scm > build/test-dwarf5.s
${CC:-clang-19} -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -no-pie $RUNTIME_OBJ build/test-dwarf5.s build/stdlib/libscheme16_stdlib.a -o build/test-dwarf5 -ldl -lm

# 2. Verify DWARF 5 compilation unit in .debug_info
echo "Checking DWARF 5 version and CU DIE..."
if readelf --debug-dump=info build/test-dwarf5 | grep -q "Version:.*5"; then
    echo "PASS: DWARF Version 5 detected in .debug_info"
else
    echo "FAIL: DWARF Version 5 missing from .debug_info"
    exit 1
fi

# 3. Verify subprogram DIEs
echo "Checking subprogram DIEs..."
if readelf --debug-dump=info build/test-dwarf5 | grep -q "DW_TAG_subprogram" && \
   readelf --debug-dump=info build/test-dwarf5 | grep -q "inner-step" && \
   readelf --debug-dump=info build/test-dwarf5 | grep -q "outer-step"; then
    echo "PASS: Subprogram DIEs for inner-step and outer-step present"
else
    echo "FAIL: Subprogram DIEs missing"
    exit 1
fi

# 4. Verify formal parameter DIEs
echo "Checking formal parameter DIEs..."
if readelf --debug-dump=info build/test-dwarf5 | grep -q "DW_TAG_formal_parameter"; then
    echo "PASS: Formal parameter DIEs present"
else
    echo "FAIL: Formal parameter DIEs missing"
    exit 1
fi

# 5. GDB Verification: Breakpoint by procedure name and inspection
echo "Running GDB procedure breakpoint verification..."
GDB_OUT=$(gdb -batch -ex "b outer-step" -ex "r" -ex "info args" build/test-dwarf5)
if echo "$GDB_OUT" | grep -q "outer-step"; then
    echo "PASS: GDB breakpoint by procedure name hit successfully"
else
    echo "FAIL: GDB failed to break on procedure name"
    echo "$GDB_OUT"
    exit 1
fi

# 6. GDB Verification: Breakpoint by source file and line
echo "Running GDB file:line breakpoint verification..."
GDB_LINE_OUT=$(gdb -batch -ex "b tests/test-dwarf5.scm:9" -ex "r" -ex "info line" build/test-dwarf5)
if echo "$GDB_LINE_OUT" | grep -q "tests/test-dwarf5.scm, line 9"; then
    echo "PASS: GDB breakpoint on tests/test-dwarf5.scm:9 hit successfully"
else
    echo "FAIL: GDB failed to break on tests/test-dwarf5.scm:9"
    echo "$GDB_LINE_OUT"
    exit 1
fi

# 7. GDB Verification: Stepping and parameter evaluation
echo "Running GDB source-level stepping and argument inspection..."
GDB_STEP_OUT=$(gdb -batch -ex "b outer-step" -ex "r" -ex "step" -ex "info args" -ex "p x" -ex "p y" build/test-dwarf5)
if echo "$GDB_STEP_OUT" | grep -q "inner-step" && \
   echo "$GDB_STEP_OUT" | grep -q "x = 19" && \
   echo "$GDB_STEP_OUT" | grep -q "y = 19"; then
    echo "PASS: GDB source stepping into inner-step and formal parameter inspection (x, y) verified"
else
    echo "FAIL: GDB stepping or parameter inspection failed"
    echo "$GDB_STEP_OUT"
    exit 1
fi

echo "=== All DWARF 5 Debug Info and Stepping Tests Passed! ==="

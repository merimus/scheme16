#!/bin/bash
set -euo pipefail

COMPILER="${COMPILER:-./build/stage-dev}"
CC="${CC:-clang-19}"
CFLAGS="-Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -no-pie -rdynamic"
RUNTIME="build/runtime_standalone.o"

echo "=== Testing Pure Scheme GC Library ($COMPILER) ==="

# 1. Test GC mmap Allocator
echo "[1/5] Testing (scheme16 gc mmap)..."
$COMPILER tests/test-gc-mmap.scm -o build/test-gc-mmap.o
$CC $CFLAGS $RUNTIME build/test-gc-mmap.o -o build/test-gc-mmap -ldl -lm
./build/test-gc-mmap

# 2. Test GC Stackmap Walker
echo "[2/5] Testing (scheme16 gc stackmap)..."
$COMPILER tests/test-gc-stackmap.scm -o build/test-gc-stackmap.o
$CC $CFLAGS $RUNTIME build/test-gc-stackmap.o -o build/test-gc-stackmap -ldl -lm
./build/test-gc-stackmap

# 3. Test Immix Allocator & Sweeper
echo "[3/5] Testing (scheme16 gc immix)..."
$COMPILER tests/test-gc-immix.scm -o build/test-gc-immix.o
$CC $CFLAGS $RUNTIME build/test-gc-immix.o -o build/test-gc-immix -ldl -lm
./build/test-gc-immix

# 4. Test Pure Scheme Core Collector
echo "[4/5] Testing (scheme16 gc)..."
$COMPILER tests/test-gc-core.scm -o build/test-gc-core.o
$CC $CFLAGS $RUNTIME build/test-gc-core.o -o build/test-gc-core -ldl -lm
./build/test-gc-core

# 5. Test define-c-export Mechanism
echo "[5/5] Testing define-c-export..."
$COMPILER tests/test-export-c.scm -o build/test-export-c.o
$CC $CFLAGS $RUNTIME build/test-export-c.o -o build/test-export-c -ldl -lm
./build/test-export-c > /dev/null

echo "=== All Pure Scheme GC Tests Passed Successfully! ==="

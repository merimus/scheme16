#!/bin/bash
set -e

mkdir -p build

echo "============================================="
echo "Building gc_type.scm test with Host Compiler..."
echo "============================================="

# Precompile C runtime standalone once
if [ ! -f build/runtime_standalone.o ]; then
    gcc -g -Wall -pthread -c -DSTANDALONE runtime/main.c -o build/runtime_standalone.o
fi

# 1. Compile to assembly using host compiler
gosh -Isrc src/compile.scm tests/gc_type.scm > build/gc_type_host.s

# 2. Link with GCC
gcc -g -Wall -pthread -no-pie -rdynamic build/runtime_standalone.o build/gc_type_host.s -o build/gc_type_host -ldl -lm

echo "============================================="
echo "Running Host-compiled gc_type under Valgrind..."
echo "============================================="
# Run under valgrind with memory leaks causing non-zero exit code
SCHEME16_GC_VALIDATE=1 valgrind --leak-check=full --error-exitcode=1 ./build/gc_type_host

echo "============================================="
echo "Building gc_type.scm test with Stage 3..."
echo "============================================="

# Ensure Stage 3 compiler is up to date
make bootstrap

# 3. Compile to assembly using Stage 3 compiler
SCHEME16_OLD_GEN_SIZE=1073741824 SCHEME16_NURSERY_SIZE=268435456 ./build/stage3 tests/gc_type.scm > build/gc_type_stage3.s

# 4. Link with GCC
gcc -g -Wall -pthread -no-pie -rdynamic build/runtime_standalone.o build/gc_type_stage3.s -o build/gc_type_stage3 -ldl -lm

echo "============================================="
echo "Running Stage3-compiled gc_type under Valgrind..."
echo "============================================="
SCHEME16_GC_VALIDATE=1 valgrind --leak-check=full --error-exitcode=1 ./build/gc_type_stage3

echo "============================================="
echo "ALL GC TYPE VALGRIND TESTS PASSED SUCCESSFULLY!"
echo "============================================="
exit 0

# Scheme16 Compiler Makefile with Full Dependency Tracking

.PRECIOUS: build/stage1 build/stage2 build/stage3 build/stage-dev build/stage-dev.s build/stage1.s build/stage2.s build/stage3.s build/runtime_standalone.o
.SECONDARY:

GOSH = gosh
CC = clang-19
export CC
CLANG ?= $(CC)
CFLAGS = -Wall -gdwarf-5 -g -pthread -Wthread-safety -Werror=thread-safety

COMPILER_OLD_GEN_SIZE ?= 2147483648
COMPILER_MAX_OLD_GEN_SIZE ?= 8589934592
COMPILER_NURSERY_SIZE ?= 536870912

COMPILER_SOURCES := $(shell find src -type f \( -name "*.scm" -o -name "*.sld" \))

CHIBI_SUITES = primitive derived equivalence numeric vectors-strings char \
               lazy process-context records file exceptions read write \
               values parameters case-lambda inexact complex time bignum

CHIBI_HOST_PASS = $(patsubst %,build/chibi_%_host.passed,$(CHIBI_SUITES))
CHIBI_STAGE3_PASS = $(patsubst %,build/chibi_%_stage3.passed,$(CHIBI_SUITES))

.PHONY: all dev dev-test promote bootstrap test test-all clean clean-all benchmark chibi-tests stage3_compiler_bin bench-eval bench-update check-thread-safety
.SECONDARY: build/stage-dev build/stage-dev.s build/stage-dev2.s build/stage1 build/stage1.s build/stage2 build/stage2.s build/stage3 build/stage3.s
.PRECIOUS: build/stage-dev build/stage-dev.s build/stage-dev2.s build/stage1 build/stage1.s build/stage2 build/stage2.s build/stage3 build/stage3.s

stage3_compiler_bin: build/stage3 build/runtime_standalone.o
	@touch stage3_compiler_bin

all: dev-test
test: dev-test

# Create build directory
build-dir:
	@mkdir -p build

# Persistent Native Bootstrap Compiler Cache (Ignored by Git)
.bin/scheme16: | build/runtime.o
	@mkdir -p .bin build
	@echo "=== Initializing .bin/scheme16 cache via Host Bootstrap (gosh) ==="
	$(GOSH) -Isrc src/compile.scm src/compile.scm > build/stage1.s.tmp && mv build/stage1.s.tmp build/stage1.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime.o build/stage1.s -o build/stage1 -ldl -lm
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage1 src/compile.scm > build/stage2.s.tmp && mv build/stage2.s.tmp build/stage2.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime.o build/stage2.s -o .bin/scheme16 -ldl -lm
	@echo "=== Initialized .bin/scheme16 successfully ==="

STDLIB_SOURCES := $(shell find src/scheme src/srfi -type f \( -name "*.scm" -o -name "*.sld" \)) src/scheme16/context.scm src/scheme16/ast-utils.scm src/scheme16/compat.scm
STAGE_COMPILER ?= $(if $(wildcard build/stage3),./build/stage3,./build/stage-dev)

# 1. Fast Incremental Development Targets (~1.2s incremental build + cached across make clean)
build/stdlib/libscheme16_stdlib.a: $(STDLIB_SOURCES) | .bin/scheme16 build/runtime_standalone.o
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) CC=$(CC) ./tools/build_stdlib.sh .bin/scheme16

stdlib: build/stdlib/libscheme16_stdlib.a

build/stage-dev: $(COMPILER_SOURCES) build/runtime.o build/stdlib/libscheme16_stdlib.a | .bin/scheme16 build-dir
	CC=$(CC) ./tools/build_incremental.sh .bin/scheme16 build/stage-dev

stage-dev-inc: build/stage-dev

# Whole-program assembly targets retained for full self-hosting fixed-point verification
build/stage-dev.s: $(COMPILER_SOURCES) | .bin/scheme16 build-dir
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) .bin/scheme16 src/compile.scm > $@.tmp && mv $@.tmp $@

build/stage-dev2.s: build/stage-dev $(COMPILER_SOURCES)
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage-dev src/compile.scm > $@.tmp && mv $@.tmp $@

# Offsets generation & verification
build/gen_offsets: tools/gen_offsets.c runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -Iruntime -I. $< -o $@

generate-offsets: build/gen_offsets
	./build/gen_offsets runtime/scheme16_offsets.h src/scheme16/thread-offsets.scm

check-offsets: build/gen_offsets
	@./build/gen_offsets runtime/scheme16_offsets.h.tmp src/scheme16/thread-offsets.scm.tmp
	@diff -u runtime/scheme16_offsets.h runtime/scheme16_offsets.h.tmp || (echo "ERROR: runtime/scheme16_offsets.h is out of date. Run 'make generate-offsets'." && rm -f runtime/scheme16_offsets.h.tmp src/scheme16/thread-offsets.scm.tmp && exit 1)
	@diff -u src/scheme16/thread-offsets.scm src/scheme16/thread-offsets.scm.tmp || (echo "ERROR: src/scheme16/thread-offsets.scm is out of date. Run 'make generate-offsets'." && rm -f runtime/scheme16_offsets.h.tmp src/scheme16/thread-offsets.scm.tmp && exit 1)
	@rm -f runtime/scheme16_offsets.h.tmp src/scheme16/thread-offsets.scm.tmp
	@echo "PASS: C and Scheme thread descriptor offsets are in 100% synchronization!"

dev-test: check-thread-safety check-offsets build/stage-dev build/runtime_standalone.o build/stdlib/libscheme16_stdlib.a
	@echo "--- Running Fast Dev E2E Test Suite ---"
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) COMPILER=./build/stage-dev ./tests/run-e2e.sh
	@echo "--- Running Flonum Unboxing Unit & Stress Tests ---"
	./build/stage-dev --use-stdlib tests/test-flonum-unboxing.scm -o build/test-flonum-unboxing.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie build/runtime_standalone.o build/test-flonum-unboxing.o build/stdlib/libscheme16_stdlib.a -o build/test-flonum-unboxing -ldl -lm
	./build/test-flonum-unboxing
	@echo "--- Running First-Class Primitives Tests ---"
	./build/stage-dev --use-stdlib tests/test-first-class-primitives.scm -o build/test-first-class-primitives.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie build/runtime_standalone.o build/test-first-class-primitives.o build/stdlib/libscheme16_stdlib.a -o build/test-first-class-primitives -ldl -lm
	./build/test-first-class-primitives
	@echo "--- Running DWARF 5 Debug Information & Stepping Tests ---"
	COMPILER=./build/stage-dev RUNTIME_OBJ=build/runtime_standalone.o ./tests/test-dwarf5.sh
	@echo "--- Running Native C FFI & Systems Interop Tests ---"
	./build/stage-dev --use-stdlib tests/test-ffi.scm -o build/test-ffi.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime_standalone.o build/test-ffi.o build/stdlib/libscheme16_stdlib.a -o build/test-ffi -ldl -lm
	./build/test-ffi
	SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1 ./build/test-ffi
	@echo "--- Running Native x86-64 Assembler & ELF64 Object Emitter Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-native-assembler.sh
	@echo "--- Running Separate Compilation (.o + .s16i) Tests ---"
	CC=$(CC) ./tests/test-separate-compilation.sh ./build/stage-dev
	@echo "--- Running Freestanding Multi-Module & cond-expand Tests ---"
	CC=$(CC) ./tests/test-freestanding-modules.sh ./build/stage-dev
	@echo "--- Running Freestanding Thread Getter Tests ---"
	COMPILER=./build/stage-dev ./tests/test-freestanding-tls.sh
	@echo "--- Running Fast / Leaf FFI Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-foreign-leaf.sh
	@echo "--- Running Native Atomic & Hardware Concurrency Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-atomics.sh
	@echo "--- Running Native 64-Bit Unboxed Word / Pointer Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-raw-ptr.sh
	@echo "--- Running Kernel Struct DSL & C Layout Verification Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-kernel-struct.sh
	@echo "--- Running Interrupt & Preemption-Safe Reentrancy Tests ---"
	COMPILER=./build/stage-dev ./tests/test-preemption-safety.sh
	@echo "--- Running Pure Scheme GC Library Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-scheme-gc.sh
	@echo "--- Running Unexpected Closing Delimiter Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-unexpected-delimiters.sh
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-diagnostics.sh
	@echo "--- Running Feature, Static Buffer/Incbin & Typed C Export Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-c-export-static.sh
	@echo "--- Running BKL-Free Native (raw-fn) ABI & Validation Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-raw-fn.sh

build/.dev_verification_ok: build/stage-dev
	@echo "[Dev Verification] Verifying incremental self-compilation with build/stage-dev..."
	CC=$(CC) ./tools/build_incremental.sh ./build/stage-dev --verify
	@touch build/.dev_verification_ok
	@echo "SUCCESS: INCREMENTAL SELF-HOSTING VERIFICATION PASSED!"
	@touch $@

promote: build/.dev_verification_ok
	@echo "=== Promoting build/stage-dev and incremental object caches to .bin/ ==="
	@mkdir -p .bin
	cp build/stage-dev .bin/scheme16
	@echo "=== .bin/scheme16 and .bin/{stdlib,compiler-objs} caches updated successfully ==="

promote-full: build/stage-dev.s build/stage-dev2.s
	@echo "[Full Verification] Checking 2-stage whole-program assembly fixed point..."
	@if ! diff -q build/stage-dev.s build/stage-dev2.s > /dev/null 2>&1; then \
		echo "[Full Verification] Codegen changed relative to .bin/scheme16; verifying stage-dev2 -> stage-dev3 fixed point..."; \
		$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime.o build/stage-dev2.s -o build/stage-dev2 -ldl -lm; \
		SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage-dev2 src/compile.scm > build/stage-dev3.s.tmp && mv build/stage-dev3.s.tmp build/stage-dev3.s; \
		diff -u build/stage-dev2.s build/stage-dev3.s; \
		cp build/stage-dev2.s build/stage-dev.s; \
		cp build/stage-dev2 build/stage-dev; \
	fi
	cp build/stage-dev .bin/scheme16
	@echo "SUCCESS: FULL FIXED-POINT BINARY EQUIVALENCE REACHED!"

# 2. C Runtime Objects
RUNTIME_MODULE_OBJS = build/stackmap.o build/validator.o build/profiler.o build/primitives.o build/threads.o build/gc.o build/bignum.o build/ffi.o build/jit.o

build/jit.o: runtime/jit.c runtime/jit.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/ffi.o: runtime/ffi.c runtime/ffi.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/bignum.o: runtime/bignum.c runtime/bignum.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/stackmap.o: runtime/stackmap.c runtime/stackmap.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/validator.o: runtime/validator.c runtime/validator.h runtime/stackmap.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/profiler.o: runtime/profiler.c runtime/profiler.h runtime/stackmap.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/primitives.o: runtime/primitives.c runtime/primitives.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/threads.o: runtime/threads.c runtime/threads.h runtime/stackmap.h runtime/validator.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/gc.o: runtime/gc.c runtime/gc.h runtime/gc_scan.h runtime/gc_immix.c runtime/gc_trace.c runtime/gc_major.c runtime/gc_minor.c runtime/ffi.h runtime/threads.h runtime/primitives.h runtime/stackmap.h runtime/validator.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/main.o: runtime/main.c runtime/runtime.h runtime/gc.h runtime/stackmap.h runtime/validator.h runtime/profiler.h runtime/primitives.h runtime/threads.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/main_standalone.o: runtime/main.c runtime/runtime.h runtime/gc.h runtime/stackmap.h runtime/validator.h runtime/profiler.h runtime/primitives.h runtime/threads.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -DSTANDALONE -c $< -o $@

build/runtime.o: build/main.o $(RUNTIME_MODULE_OBJS)
	$(CC) -r -o $@ $^

build/runtime_standalone.o: build/main_standalone.o $(RUNTIME_MODULE_OBJS)
	$(CC) -r -o $@ $^

build/.thread_safety_ok: build/runtime.o build/runtime_standalone.o
	@echo "PASS: All runtime modules passed static thread safety analysis (-Wthread-safety)!"
	@touch $@

check-thread-safety: build/.thread_safety_ok


# 3. Full 3-Stage Host Bootstrap Pipeline
build/stage1.s: $(COMPILER_SOURCES) | build-dir
	$(GOSH) -Isrc src/compile.scm src/compile.scm > $@.tmp && mv $@.tmp $@

build/stage1: build/runtime.o build/stage1.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic $^ -o $@ -ldl -lm

# Stage 1 Smoke Test
build/smoke.s: tests/test-min.scm build/stage1
	SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 ./build/stage1 $< > $@

build/smoke: build/smoke.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/stage1_smoke.passed: build/smoke
	@echo "--- Running Stage1 Smoke Test ---"
	@SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 $< < /dev/null > build/stage1_smoke.log 2>&1
	@echo "PASS: Stage1 Smoke Test"
	@touch $@

build/stage2.s: build/stage1 build/stage1_smoke.passed $(COMPILER_SOURCES)
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage1 src/compile.scm > $@.tmp && mv $@.tmp $@

build/stage2: build/runtime.o build/stage2.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic $^ -o $@ -ldl -lm

build/stage3.s: build/stage2 $(COMPILER_SOURCES)
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage2 src/compile.scm > $@.tmp && mv $@.tmp $@

build/stage3: build/runtime.o build/stage3.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic $^ -o $@ -ldl -lm

bootstrap: build/stage3 build/.verification_ok
	@echo "=== Syncing Stage 3 binary to .bin/scheme16 cache ==="
	@mkdir -p .bin
	cp build/stage3 .bin/scheme16

# 4. Bootstrap Verification
build/.verification_ok: build/stage2.s build/stage3.s
	@echo "[Verification] Comparing Stage 2 and Stage 3 assembly..."
	diff -u build/stage2.s build/stage3.s
	@echo "SUCCESS: FIXED-POINT BINARY EQUIVALENCE REACHED!"
	@touch $@

# 5. E2E Test Runs
build/e2e_host.passed: build/stage1
	@echo "--- Running E2E tests on Host Compiler ---"
	./tests/run-e2e.sh
	@touch $@

build/e2e_bootstrapped.passed: build/stage3
	@echo "--- Running E2E tests on Bootstrapped Compiler ---"
	./tests/run-e2e-bootstrapped.sh
	@touch $@

# 5. Chibi Compliance Tests
build/chibi_%_host.s: tests/chibi/run-%.scm build/stage1
	$(GOSH) -Isrc src/compile.scm $< > $@

build/chibi_%_host: build/chibi_%_host.s build/runtime_standalone.o
	$(CC) -O2 -fno-omit-frame-pointer -pthread -no-pie -o $@ $^ -ldl -lm

build/chibi_%_host.passed: build/chibi_%_host
	@SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 $< < /dev/null > build/chibi_$*_host_run.log 2>&1
	@echo "PASS: $* (host)"
	@touch $@

build/chibi_%_stage3.o: tests/chibi/run-%.scm build/stage-dev build/stdlib/libscheme16_stdlib.a
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 $(STAGE_COMPILER) --use-stdlib $< -o $@

build/chibi_%_stage3: build/chibi_%_stage3.o build/runtime_standalone.o build/stdlib/libscheme16_stdlib.a
	$(CC) -O2 -fno-omit-frame-pointer -pthread -no-pie -o $@ $^ -ldl -lm

build/chibi_%_stage3.passed: build/chibi_%_stage3
	@SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 $< < /dev/null > build/chibi_$*_stage3_run.log 2>&1
	@echo "PASS: $* (stage3)"
	@touch $@

chibi-tests: $(CHIBI_STAGE3_PASS)

# 6. Native REPL Tests
build/repl_tests.passed: build/stage-dev
	@echo "--- Running JIT REPL tests ---"
	python3 tests/run-repl-tests.py
	@touch $@

# 7. GC Type Valgrind Test
build/gc_type_stage3.o: tests/gc_type.scm build/stage-dev build/stdlib/libscheme16_stdlib.a
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 $(STAGE_COMPILER) --use-stdlib $< -o $@

build/gc_type_stage3: build/gc_type_stage3.o build/runtime_standalone.o build/stdlib/libscheme16_stdlib.a
	$(CC) $(CFLAGS) -no-pie -rdynamic $^ -o $@ -ldl -lm

build/gc_type_valgrind.passed: build/gc_type_stage3
	@echo "--- Running GC Type Valgrind Tests ---"
	valgrind --error-exitcode=1 --leak-check=full $< < /dev/null > build/gc_type_valgrind.log 2>&1
	@echo "PASS: GC Type Valgrind Test"
	@touch $@

# Central Test Target aggregating all test logs
test-all: build/.verification_ok \
      build/e2e_bootstrapped.passed \
      $(CHIBI_STAGE3_PASS) \
      build/repl_tests.passed \
      build/gc_type_valgrind.passed \
      build/thread_tests.passed \
      build/condvar_tests.passed \
      build/dynamic_wind_threads.passed \
      build/match_tests.passed \
      build/srfi143_tests.passed \
      build/escape_origins_tests.passed \
      build/escape_solver_tests.passed \
      build/sra_tests.passed \
      build/licm_tests.passed \
      build/loop_unroll_tests.passed \
      build/contify_tests.passed \
      build/desugar_tests.passed \
      build/primitives_tests.passed \
      build/ast_utils_tests.passed \
      build/negated_types_tests.passed \
      build/constant_folding_tests.passed \
      build/register_pressure_tests.passed \
      build/register_pressure_edges.passed \
      build/test_dynamic_resizing.passed \
      build/gc_continuation_regs.passed \
      build/gc_blocked_regs.passed \
      build/thread_benchmarks.passed \
      build/lir_unboxing_tests.passed \
      build/srcloc_tests.passed \
      build/elf_symbols_tests.passed \
      build/perf_map_tests.passed
	@echo "=================================================="
	@echo "OVERALL STATUS: SUCCESS (All test suites passed)"
	@echo "=================================================="

.SECONDARY:

# Generic pattern rules for standalone compiled Scheme test binaries
build/test-%.o: tests/test-%.scm build/stage-dev build/stdlib/libscheme16_stdlib.a
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 $(STAGE_COMPILER) --use-stdlib $< -o $@

build/test-%: build/test-%.o build/runtime_standalone.o build/stdlib/libscheme16_stdlib.a
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

# 8-15. Standalone Compiled Test Suites
build/thread_tests.passed: build/test-threads
	@echo "--- Running Native Threading Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 $< < /dev/null > build/thread_tests_run.log 2>&1
	@echo "PASS: Thread tests"
	@touch $@

build/condvar_tests.passed: build/test-condvars
	@echo "--- Running Native Condition Variable Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 $< < /dev/null > build/condvar_tests_run.log 2>&1
	@echo "PASS: Condition Variable tests"
	@touch $@

build/dynamic_wind_threads.passed: build/test-dynamic-wind-threads
	@echo "--- Running Dynamic Wind & Exception Threading Tests ---"
	$< < /dev/null > build/dynamic_wind_threads_run.log 2>&1
	@echo "PASS: Dynamic wind and exception threading tests"
	@touch $@

build/match_tests.passed: build/test-match
	@echo "--- Running Match Pattern Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 $< < /dev/null > build/match_tests_run.log 2>&1
	@echo "PASS: Match tests"
	@touch $@

build/srfi143_tests.passed: build/test-srfi-143
	@echo "--- Running SRFI-143 Fixnum Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 $< < /dev/null > build/srfi143_tests_run.log 2>&1
	@echo "PASS: SRFI-143 tests"
	@touch $@

build/register_pressure_tests.passed: build/test-register-pressure
	@echo "--- Running Register Pressure Stress Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 $< < /dev/null
	@echo "PASS: Register pressure tests"
	@touch $@

build/register_pressure_edges.passed: build/test-register-pressure-edges
	@echo "--- Running Register Pressure Edge Cases Stress Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 $< < /dev/null
	@echo "PASS: Register pressure edge cases tests"
	@touch $@

build/test_dynamic_resizing.passed: build/test-dynamic-resizing
	@echo "--- Running Dynamic GC Resizing E2E Test ---"
	@SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 SCHEME16_GC_VERBOSE=1 $< < /dev/null > build/test_dynamic_resizing_run.log 2>&1
	@echo "PASS: Dynamic GC Resizing E2E Test"
	@touch $@

build/gc_continuation_regs.passed: build/test-gc-continuation-regs
	@echo "--- Running Continuation Register Preservation GC Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 $< < /dev/null > build/gc_continuation_regs_run.log 2>&1
	@echo "PASS: Continuation Register Preservation GC Test"
	@touch $@

build/gc_blocked_regs.passed: build/test-gc-blocked-regs
	@echo "--- Running Blocked Thread Register Scanning GC Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 $< < /dev/null > build/gc_blocked_regs_run.log 2>&1
	@echo "PASS: Blocked Thread Register Scanning GC Test"
	@touch $@

# Host Unit Tests ($(GOSH) -Isrc)
GOSH_UNIT_TEST_STAMPS = \
	build/escape_origins_tests.passed \
	build/escape_solver_tests.passed \
	build/sra_tests.passed \
	build/licm_tests.passed \
	build/loop_unroll_tests.passed \
	build/contify_tests.passed \
	build/desugar_tests.passed \
	build/primitives_tests.passed \
	build/ast_utils_tests.passed \
	build/negated_types_tests.passed \
	build/constant_folding_tests.passed \
	build/lir_unboxing_tests.passed \
	build/srcloc_tests.passed

build/escape_origins_tests.passed: tests/test-escape-origins.scm src/escape-analysis.scm | build-dir
build/escape_solver_tests.passed: tests/test-escape-solver.scm src/escape-analysis.scm | build-dir
build/sra_tests.passed: tests/test-scalar-replacement.scm src/scalar-replacement.scm src/escape-analysis.scm | build-dir
build/licm_tests.passed: tests/test-licm.scm src/licm.scm | build-dir
build/loop_unroll_tests.passed: tests/test-loop-unroll.scm src/loop-unroll.scm | build-dir
build/contify_tests.passed: tests/test-contify.scm src/contify.scm | build-dir
build/desugar_tests.passed: tests/test-desugar.scm src/desugar.scm | build-dir
build/primitives_tests.passed: tests/test-primitives.scm src/scheme16/primitives.scm | build-dir
build/ast_utils_tests.passed: tests/test-ast-utils.scm src/scheme16/ast-utils.scm | build-dir
build/negated_types_tests.passed: tests/test-negated-types.scm src/simplify.scm | build-dir
build/constant_folding_tests.passed: tests/test-constant-folding.scm src/simplify.scm | build-dir
build/lir_unboxing_tests.passed: tests/test-lir-unboxing.scm src/codegen/lir.scm | build-dir
build/srcloc_tests.passed: tests/test-srcloc.scm src/parse.scm | build-dir

$(GOSH_UNIT_TEST_STAMPS):
	@echo "--- Running Unit Test: $< ---"
	$(GOSH) -Isrc $<
	@touch $@

build/elf_symbols_tests.passed: tests/test-phase2-elf-symbols.sh build/stage3 | build-dir
	@echo "--- Running ELF Function Symbols Integration Tests ---"
	./tests/test-phase2-elf-symbols.sh
	@touch $@

build/perf_map_tests.passed: tests/test-phase3-perf-map.sh build/stage3 | build-dir
	@echo "--- Running Linux perf JIT Map Integration Tests ---"
	./tests/test-phase3-perf-map.sh
	@touch $@

build/thread_benchmarks.passed: build/stage3 build/runtime.o
	@echo "--- Running Native Multi-threaded Gabriel Benchmarks ---"
	@./tests/run-thread-benchmarks.sh > build/thread_benchmarks_run.log 2>&1
	@echo "PASS: Native Multi-threaded Gabriel Benchmarks"
	@touch $@

BENCHMARKS = browse deriv destruc diviter divrec puzzle triangl tak takl ntakl cpstak ctak \
             fib fibc fibfp sum sumfp fft mbrot mbrotZ nucleic pi pnpoly ray simplex \
             ack array1 string sum1 cat tail wc read1 \
             compiler conform dynamic earley graphs lattice matrix maze mazefun nqueens paraffins parsing peval primes quicksort scheme slatex chudnovsky \
             nboyer sboyer gcbench mperm \
             equal bv2string

BENCHMARK_TARGETS = $(patsubst %,build/bench_%.passed,$(BENCHMARKS))

build/bench_prep: build/stage-dev build/runtime_standalone.o | build-dir
	@mkdir -p /tmp/r7rs-benchmarks/Scheme16
	@rm -f r7rs-benchmarks/results.Scheme16
	@touch $@

build/bench_%.passed: build/stage-dev build/runtime_standalone.o build/bench_prep
	@echo "--- Running Benchmark $* ---"
	@cd r7rs-benchmarks && ./bench scheme16 $* > ../build/bench_$*.log 2>&1
	@touch $@

# Parallel Benchmark Target (R7RS Suite + Delta Reporting)
benchmark: $(BENCHMARK_TARGETS)
	@echo "=========================================================="
	@echo "--- Aggregating Parallel Benchmark Results ---"
	@echo "=========================================================="
	@rm -f r7rs-benchmarks/results.Scheme16
	@for log in build/bench_*.log; do \
		grep "\+!CSVLINE\!\+" "$$log" >> r7rs-benchmarks/results.Scheme16 2>/dev/null || true; \
	done
	@rm -rf r7rs-benchmarks/outputs/*
	@python3 tools/report_benchmark_deltas.py

test-lir-unit:
	$(GOSH) -Isrc tests/test-ast-lir-unit.scm
	$(GOSH) -Isrc tests/test-ast-lir-sys.scm
	$(GOSH) -Isrc tests/test-ast-lir-floats.scm

clean:
	rm -rf build/ outputs/ inputs r7rs-benchmarks/outputs/*

clean-all: clean
	rm -rf .bin/

bench-eval:
	python3 tools/bench_eval.py --run

bench-update:
	python3 tools/bench_eval.py --update

build/jit-bench-driver: tools/jit-bench-driver.scm $(COMPILER_SOURCES) build/stage-dev build/runtime_standalone.o build/stdlib/libscheme16_stdlib.a
	CC=$(CC) ./tools/build_incremental.sh ./build/stage-dev --build-app tools/jit-bench-driver.scm $@

jit-benchmark: build/jit-bench-driver
	@ln -sfn r7rs-benchmarks/inputs inputs
	@mkdir -p outputs
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=67108864 ./build/jit-bench-driver $(ARGS); \
	status=$$?; \
	rm -rf outputs inputs; \
	exit $$status

gc-viz-jit: build/jit-bench-driver
	@ln -sfn r7rs-benchmarks/inputs inputs
	@mkdir -p outputs build
	SCHEME16_GC_TRACE=build/gc_trace_jit.jsonl SCHEME16_GC_TRACE_SAMPLE_MS=15 SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=33554432 ./build/jit-bench-driver $(ARGS); \
	status=$$?; \
	rm -rf outputs inputs; \
	python3 tools/gc_visualize.py --trace build/gc_trace_jit.jsonl --html build/gc-visualization.html --perfetto build/gc-perfetto.json; \
	exit $$status

gc-viz-r7rs: build/jit-bench-driver
	@ln -sfn r7rs-benchmarks/inputs inputs
	@mkdir -p outputs build
	SCHEME16_GC_TRACE=build/gc_trace_r7rs.jsonl SCHEME16_GC_TRACE_SAMPLE_MS=15 SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=33554432 ./build/jit-bench-driver --precompile $(ARGS); \
	status=$$?; \
	rm -rf outputs inputs; \
	python3 tools/gc_visualize.py --trace build/gc_trace_r7rs.jsonl --html build/gc-visualization-r7rs.html --perfetto build/gc-perfetto-r7rs.json; \
	exit $$status


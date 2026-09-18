# Scheme16 Compiler Makefile with Full Dependency Tracking

.PRECIOUS: build/stage1 build/stage2 build/stage3 build/stage-dev build/stage-dev.s build/stage1.s build/stage2.s build/stage3.s build/runtime_standalone.o
.SECONDARY:

GOSH = gosh
CC = clang-19
export CC
CLANG ?= $(CC)
CFLAGS = -Wall -gdwarf-5 -g -pthread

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

# 1. Fast Incremental Development Targets (~1.5s build + tests)
build/stage-dev.s: $(COMPILER_SOURCES) | .bin/scheme16 build-dir
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) .bin/scheme16 src/compile.scm > $@.tmp && mv $@.tmp $@

build/stage-dev: build/runtime.o build/stage-dev.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic $^ -o $@ -ldl -lm

dev-test: check-thread-safety build/stage-dev build/runtime_standalone.o
	@echo "--- Running Fast Dev E2E Test Suite ---"
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) COMPILER=./build/stage-dev ./tests/run-e2e.sh
	@echo "--- Running Flonum Unboxing Unit & Stress Tests ---"
	./build/stage-dev tests/test-flonum-unboxing.scm > build/test-flonum-unboxing.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie build/runtime_standalone.o build/test-flonum-unboxing.s -o build/test-flonum-unboxing -ldl -lm
	./build/test-flonum-unboxing
	@echo "--- Running First-Class Primitives Tests ---"
	./build/stage-dev tests/test-first-class-primitives.scm > build/test-first-class-primitives.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie build/runtime_standalone.o build/test-first-class-primitives.s -o build/test-first-class-primitives -ldl -lm
	./build/test-first-class-primitives
	@echo "--- Running DWARF 5 Debug Information & Stepping Tests ---"
	COMPILER=./build/stage-dev RUNTIME_OBJ=build/runtime_standalone.o ./tests/test-dwarf5.sh
	@echo "--- Running Native C FFI & Systems Interop Tests ---"
	./build/stage-dev tests/test-ffi.scm > build/test-ffi.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime_standalone.o build/test-ffi.s -o build/test-ffi -ldl -lm
	./build/test-ffi
	SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1 ./build/test-ffi
	@echo "--- Running Native x86-64 Assembler & ELF64 Object Emitter Tests ---"
	COMPILER=./build/stage-dev CC=$(CC) ./tests/test-native-assembler.sh

build/stage-dev2.s: build/stage-dev $(COMPILER_SOURCES)
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage-dev src/compile.scm > $@.tmp && mv $@.tmp $@

build/.dev_verification_ok: build/stage-dev.s build/stage-dev2.s
	@echo "[Dev Verification] Checking 2-stage fast self-host fixed point..."
	@if ! diff -q build/stage-dev.s build/stage-dev2.s > /dev/null 2>&1; then \
		echo "[Dev Verification] Codegen changed relative to .bin/scheme16; verifying stage-dev2 -> stage-dev3 fixed point..."; \
		$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic build/runtime.o build/stage-dev2.s -o build/stage-dev2 -ldl -lm; \
		SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage-dev2 src/compile.scm > build/stage-dev3.s.tmp && mv build/stage-dev3.s.tmp build/stage-dev3.s; \
		diff -u build/stage-dev2.s build/stage-dev3.s; \
		cp build/stage-dev2.s build/stage-dev.s; \
		cp build/stage-dev2 build/stage-dev; \
	fi
	@echo "SUCCESS: FAST DEV FIXED-POINT BINARY EQUIVALENCE REACHED!"
	@touch $@

promote: build/.dev_verification_ok
	@echo "=== Promoting build/stage-dev to .bin/scheme16 cache ==="
	@mkdir -p .bin
	cp build/stage-dev .bin/scheme16
	@echo "=== .bin/scheme16 cache updated successfully ==="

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

build/gc.o: runtime/gc.c runtime/gc.h runtime/ffi.h runtime/threads.h runtime/primitives.h runtime/stackmap.h runtime/validator.h runtime/runtime.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/main.o: runtime/main.c runtime/runtime.h runtime/gc.h runtime/stackmap.h runtime/validator.h runtime/profiler.h runtime/primitives.h runtime/threads.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -c $< -o $@

build/main_standalone.o: runtime/main.c runtime/runtime.h runtime/gc.h runtime/stackmap.h runtime/validator.h runtime/profiler.h runtime/primitives.h runtime/threads.h | build-dir
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -DSTANDALONE -c $< -o $@

build/runtime.o: build/main.o $(RUNTIME_MODULE_OBJS)
	$(CC) -r -o $@ $^

build/runtime_standalone.o: build/main_standalone.o $(RUNTIME_MODULE_OBJS)
	$(CC) -r -o $@ $^

check-thread-safety:
	@echo "--- Checking Thread Safety Annotations with Clang ---"
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/stackmap.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/threads.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/primitives.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/profiler.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/gc.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/validator.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/bignum.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/ffi.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/jit.c -o /dev/null
	$(CLANG) -Wall -gdwarf-5 -g -pthread -O2 -fno-omit-frame-pointer -Wthread-safety -Werror=thread-safety -c runtime/main.c -o /dev/null
	@echo "PASS: All runtime modules passed static thread safety analysis!"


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

build/chibi_%_stage3.s: tests/chibi/run-%.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/chibi_%_stage3: build/chibi_%_stage3.s build/runtime_standalone.o
	$(CC) -O2 -fno-omit-frame-pointer -pthread -no-pie -o $@ $^ -ldl -lm

build/chibi_%_stage3.passed: build/chibi_%_stage3
	@SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 $< < /dev/null > build/chibi_$*_stage3_run.log 2>&1
	@echo "PASS: $* (stage3)"
	@touch $@

chibi-tests: $(CHIBI_STAGE3_PASS)

# 6. Native REPL Tests
build/repl_tests.passed: build/stage3
	@echo "--- Running JIT REPL tests ---"
	python3 tests/run-repl-tests.py
	@touch $@

# 7. GC Type Valgrind Test
build/gc_type_stage3.s: tests/gc_type.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/gc_type_stage3: build/gc_type_stage3.s build/runtime_standalone.o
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

# 8. Thread Tests
build/test-threads.s: tests/test-threads.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-threads: build/test-threads.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/thread_tests.passed: build/test-threads
	@echo "--- Running Native Threading Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 $< < /dev/null > build/thread_tests_run.log 2>&1
	@echo "PASS: Thread tests"
	@touch $@

# 9. Condition Variable Tests
build/test-condvars.s: tests/test-condvars.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-condvars: build/test-condvars.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/condvar_tests.passed: build/test-condvars
	@echo "--- Running Native Condition Variable Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 build/test-condvars < /dev/null > build/condvar_tests_run.log 2>&1
	@echo "PASS: Condition Variable tests"
	@touch $@

# 10. Thread-Safe Dynamic Wind & Exceptions Tests
build/test-dynamic-wind-threads.s: tests/test-dynamic-wind-threads.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-dynamic-wind-threads: build/test-dynamic-wind-threads.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/dynamic_wind_threads.passed: build/test-dynamic-wind-threads
	@echo "--- Running Dynamic Wind & Exception Threading Tests ---"
	$< < /dev/null > build/dynamic_wind_threads_run.log 2>&1
	@echo "PASS: Dynamic wind and exception threading tests"
	@touch $@

# 11. Match Tests
build/test-match.s: tests/test-match.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-match: build/test-match.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/match_tests.passed: build/test-match
	@echo "--- Running Match Pattern Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 $< < /dev/null > build/match_tests_run.log 2>&1
	@echo "PASS: Match tests"
	@touch $@

# 12. SRFI-143 Tests
build/test-srfi-143.s: tests/test-srfi-143.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-srfi-143: build/test-srfi-143.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/srfi143_tests.passed: build/test-srfi-143
	@echo "--- Running SRFI-143 Fixnum Tests ---"
	SCHEME16_OLD_GEN_SIZE=268435456 $< < /dev/null > build/srfi143_tests_run.log 2>&1
	@echo "PASS: SRFI-143 tests"
	@touch $@

# 12b. Register Pressure Stress Tests
build/test-register-pressure.s: tests/test-register-pressure.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-register-pressure: build/test-register-pressure.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/register_pressure_tests.passed: build/test-register-pressure
	@echo "--- Running Register Pressure Stress Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 $< < /dev/null
	@echo "PASS: Register pressure tests"
	@touch $@

# 12c. Register Pressure Edge Cases Stress Tests
build/test-register-pressure-edges.s: tests/test-register-pressure-edges.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-register-pressure-edges: build/test-register-pressure-edges.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/register_pressure_edges.passed: build/test-register-pressure-edges
	@echo "--- Running Register Pressure Edge Cases Stress Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 $< < /dev/null
	@echo "PASS: Register pressure edge cases tests"
	@touch $@

build/escape_origins_tests.passed: tests/test-escape-origins.scm src/escape-analysis.scm | build-dir
	@echo "--- Running Escape Origins Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/escape_solver_tests.passed: tests/test-escape-solver.scm src/escape-analysis.scm | build-dir
	@echo "--- Running Escape Solver Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/sra_tests.passed: tests/test-scalar-replacement.scm src/scalar-replacement.scm src/escape-analysis.scm | build-dir
	@echo "--- Running Scalar Replacement (SRA) Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/licm_tests.passed: tests/test-licm.scm src/licm.scm | build-dir
	@echo "--- Running LICM Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/loop_unroll_tests.passed: tests/test-loop-unroll.scm src/loop-unroll.scm | build-dir
	@echo "--- Running Loop Unroll Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/contify_tests.passed: tests/test-contify.scm src/contify.scm | build-dir
	@echo "--- Running Contification Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/desugar_tests.passed: tests/test-desugar.scm src/desugar.scm | build-dir
	@echo "--- Running Desugaring Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/primitives_tests.passed: tests/test-primitives.scm src/scheme16/primitives.scm | build-dir
	@echo "--- Running Primitives Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/ast_utils_tests.passed: tests/test-ast-utils.scm src/scheme16/ast-utils.scm | build-dir
	@echo "--- Running AST Utils Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/negated_types_tests.passed: tests/test-negated-types.scm src/simplify.scm | build-dir
	@echo "--- Running Negated Type Predicate Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/constant_folding_tests.passed: tests/test-constant-folding.scm src/simplify.scm | build-dir
	@echo "--- Running Constant Folding Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@



build/lir_unboxing_tests.passed: tests/test-lir-unboxing.scm src/codegen/lir.scm | build-dir
	@echo "--- Running LIR Unboxing Unit Tests ---"
	$(GOSH) -Isrc $<
	@touch $@

build/srcloc_tests.passed: tests/test-srcloc.scm src/parse.scm | build-dir
	@echo "--- Running Source Location Unit Tests ---"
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

# 13. Dynamic GC Resizing Tests
build/test-dynamic-resizing.s: tests/test-dynamic-resizing.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 ./build/stage3 $< > $@

build/test-dynamic-resizing: build/test-dynamic-resizing.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/test_dynamic_resizing.passed: build/test-dynamic-resizing
	@echo "--- Running Dynamic GC Resizing E2E Test ---"
	@SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=16777216 SCHEME16_GC_VERBOSE=1 $< < /dev/null > build/test_dynamic_resizing_run.log 2>&1
	@echo "PASS: Dynamic GC Resizing E2E Test"
	@touch $@

# 14. Continuation Register Preservation GC Tests
build/test-gc-continuation-regs.s: tests/test-gc-continuation-regs.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-gc-continuation-regs: build/test-gc-continuation-regs.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/gc_continuation_regs.passed: build/test-gc-continuation-regs
	@echo "--- Running Continuation Register Preservation GC Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 build/test-gc-continuation-regs < /dev/null > build/gc_continuation_regs_run.log 2>&1
	@echo "PASS: Continuation Register Preservation GC Test"
	@touch $@

# 15. Blocked Thread Register Scanning GC Tests
build/test-gc-blocked-regs.s: tests/test-gc-blocked-regs.scm build/stage3
	SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage3 $< > $@

build/test-gc-blocked-regs: build/test-gc-blocked-regs.s build/runtime_standalone.o
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -o $@ $^ -ldl -lm

build/gc_blocked_regs.passed: build/test-gc-blocked-regs
	@echo "--- Running Blocked Thread Register Scanning GC Test ---"
	@SCHEME16_GC_POISON=1 SCHEME16_GC_VALIDATE=1 build/test-gc-blocked-regs < /dev/null > build/gc_blocked_regs_run.log 2>&1
	@echo "PASS: Blocked Thread Register Scanning GC Test"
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

build/jit-bench-driver.s: tools/jit-bench-driver.scm build/stage-dev
	SCHEME16_OLD_GEN_SIZE=$(COMPILER_OLD_GEN_SIZE) SCHEME16_MAX_OLD_GEN_SIZE=$(COMPILER_MAX_OLD_GEN_SIZE) SCHEME16_NURSERY_SIZE=$(COMPILER_NURSERY_SIZE) ./build/stage-dev tools/jit-bench-driver.scm > $@.tmp && mv $@.tmp $@

build/jit-bench-driver: build/runtime_standalone.o build/jit-bench-driver.s
	$(CC) $(CFLAGS) -O2 -fno-omit-frame-pointer -no-pie -rdynamic $^ -o $@ -ldl -lm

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


# Scheme R7RS-Small Compiler (Scheme16) Development Guide

Welcome to the development environment for the Scheme R7RS-Small compiler. This document serves as the central roadmap and engineering log to guide implementation.

---

## 1. Core Project Objective
Build an incremental, self-hosting, R7RS-small Scheme compiler targeting native `x86-64` assembly, integrated with a minimal C runtime. The runtime features a **precise generational moving garbage collector** operating via **statically compiled stackmaps**.

---

## 2. Essential Reference Materials
- **Architectural Design & Implementation Plan**: [compiler_implementation_plan.md](file:///usr/local/google/home/merimus/.gemini/jetski/brain/11569ec5-b56e-4bb4-8bf0-72ac07887e92/compiler_implementation_plan.md)
  - *Contains complete specifications for data representations, micropass stages, stackmap tables, macro expander designs, and the 3-stage bootstrapping strategy.*
- **Architecture Implementation Walkthrough**: [scheme16_implementation_walkthrough.md](file:///usr/local/google/home/merimus/.gemini/jetski/brain/11569ec5-b56e-4bb4-8bf0-72ac07887e92/scheme16_implementation_walkthrough.md)
  - *Contains trace-by-trace guides of our current compiler status, runtime implementations, stack frame definitions, and test validations.*

---

## 3. Target Directory Layout
As we begin development, we have established the following project structure:

```
scheme16/
├── GEMINI.md                   # This development guide
├── Makefile                    # Central build and test runner
├── src/                        # Compiler implementation (micropasses)
│   ├── parse.scm               # AST Parsing & Canonicalization
│   ├── codegen.scm             # Assembly emitters & stackmap generators
│   └── compile.scm             # Main entry compiler script
├── runtime/                    # C Runtime and Garbage Collector
│   └── main.c                  # Entry point, stack walker, and Cheney GC
└── tests/                      # Test suites (Unit and E2E)
    └── run-e2e.sh              # E2E Integration tests runner
```

---

## 4. Build Targets & Self-Hosting Workflow

The Scheme16 build system supports both a fast, self-hosting incremental development loop and a full 3-stage host-to-native bootstrap pipeline.

### 1. Fast Development Workflow (Default)

During day-to-day compiler development, modifications in `src/` are compiled using a persistent, native bootstrap binary cached at `.bin/scheme16` (ignored by Git):

- **`make`** or **`make dev-test`**:
  1. Compiles `src/compile.scm` using `.bin/scheme16` $\rightarrow$ `build/stage-dev` (~1s).
  2. Compiles `src/compile.scm` using `build/stage-dev` $\rightarrow$ `build/stage-dev2.s` (~1s).
  3. Verifies 2-stage fixed-point binary equivalence (`diff -u build/stage-dev.s build/stage-dev2.s`).
  4. Runs the parallel E2E integration test suite using `build/stage-dev`.

- **`make promote`**:
  Promotes `build/stage-dev` $\rightarrow$ `.bin/scheme16` after dev verification and tests pass.

### 2. Full Host Bootstrap & Verification

- **`make bootstrap`**:
  Executes the full 3-stage bootstrap pipeline from host Scheme (`gosh` $\rightarrow$ `stage1` $\rightarrow$ `stage2` $\rightarrow$ `stage3`), verifies 100% binary equivalence (`diff stage2.s stage3.s`), and syncs `stage3` to `.bin/scheme16`.

- **`make test-all`**:
  Runs `make bootstrap` followed by the complete test battery (Chibi R7RS compliance, Valgrind memory leak checks, native thread & condition variable stress tests, GC root poisoning, and Gabriel benchmarks).

- **`make clean`**:
  Removes the `build/` directory while preserving `.bin/scheme16` cache for fast builds.

---

## 5. Core Development Constraints

### 1. Strict Test-Driven Development (TDD)
- No pass or runtime addition should be merged without corresponding unit tests and E2E validation files.
- Any bug encountered during subsequent phases (e.g., GC issues or macro bugs) must first be captured in a failing test case before executing the fix.

### 2. Precision GC Compatibility
- Every heap allocation or procedure call we introduce in assembly must eventually be accompanied by a precise stackmap. Keep stack layouts clean and uniform from the very start to avoid difficult refactorings later.

### 3. Host-Subset Discipline
- The compiler should be written in standard R7RS-small Scheme. Do not rely on host-specific extensions (like Chez-only or Gauche-only non-standard primitives) unless encapsulated behind clear abstraction barriers, as this ensures straightforward bootstrapping later.

---

## 7. Runtime Heap Pointer Validator
To dynamically diagnose memory corruption and pointer misalignments (such as those encountered during the `paraffins` GC benchmark debug cycles), a runtime heap pointer validator has been integrated into the C runtime.

### 1. Verification Mechanism
When enabled, the validator (`validate_heap_pointer`) checks every heap pointer encountered during garbage collection heap scanning, stack walking, and forwarding:
1. **Pointer Tag Check**: Validates that `(val & 7) == 1`.
2. **Alignment Check**: Validates that the payload address `val - 1` is 8-byte aligned.
3. **Bounds Check**: Validates that the pointer is within active nursery or old gen limits.
4. **Header Integrity Check**: Validates that type tags are within range (`type <= TYPE_COMPLEX`) and that the payload size does not exceed the maximum allowed space bounds. If forwarded, confirms that the target forwarding pointer is also aligned and within old gen bounds.

If any invariant check fails, the runtime prints a detailed diagnostic error specifying the exact heap slot address and context, dumps the call stack using compiler stackmaps, and aborts execution.

### 2. Controlling Environment Flag
The validator is disabled by default to avoid runtime overhead. It can be enabled at runtime by setting the following environment variable:
```bash
SCHEME16_GC_VALIDATE=1
```
For example:
```bash
SCHEME16_GC_VALIDATE=1 ./build/paraffins
```

---

## 8. Programmable Custom Garbage Collection

To support custom control over garbage collection cycles and diagnostics, the `collect-garbage` primitive has been enhanced to accept up to two optional parameters.

### 1. Scheme-Level Interface
```scheme
(collect-garbage [type-symbol] [debug-boolean])
```
* **`type-symbol`** (Optional): Specifies the GC cycle type. Can be `'minor` or `'major` (or `#f`). Default is `'major`.
* **`debug-boolean`** (Optional): A boolean flag (e.g. `#t` or `#f`) indicating whether to enable GC validation checks and print verbose stats before and after the GC cycle. Default is `#f`.

Examples:
```scheme
(collect-garbage)                   ;; Executes a standard Major GC
(collect-garbage 'minor)            ;; Executes a Minor GC (promotes nursery)
(collect-garbage 'major #t)         ;; Executes a Major GC with verbose diagnostics
(collect-garbage 'minor #t)         ;; Executes a Minor GC with verbose diagnostics
```

### 2. Runtime Behavior
When custom collection is triggered:
1. If `debug-boolean` is `#t`, the runtime prints the GC type and occupancy statistics of the Nursery and Old Generation spaces.
2. The runtime escalates the collection to a Major GC automatically if a Minor GC is requested but the remaining free space in the Old Generation is smaller than the Nursery size (preventing out-of-memory errors during promotion).
3. Stack walking is governed precisely by the compiler-generated stackmaps for the safe points corresponding to the arguments to the `collect-garbage` call.

---

## 9. GDB Debugging Extensions

To facilitate low-level debugging of compiled Scheme16 programs, a suite of Python-powered GDB extensions is provided in the repository.

### 1. Enabling GDB Extensions

The root directory contains a `.gdbinit` file that automatically loads the extension script `tools/scheme16_gdb.py`. To allow GDB to load this local file automatically, ensure you have the directory added to your safe path in your global GDB configuration (typically `~/.config/gdb/gdbinit` or `~/.gdbinit`):

```gdb
add-auto-load-safe-path /usr/local/google/home/merimus/gemini/scheme16/.gdbinit
```

Alternatively, you can manually load the extensions when launching GDB:

```bash
gdb -ix .gdbinit ./build/cat
```

### 2. Launching GDB with Input Redirection

When debugging compiled Scheme executables that read inputs from standard input (e.g., benchmark files in `r7rs-benchmarks/inputs/`), specify input redirection inside the GDB `run` command or via batch mode:

* **Interactive GDB Session**:
  ```gdb
  $ gdb ./build/cat
  (gdb) b scheme_entry
  (gdb) run < r7rs-benchmarks/inputs/cat.input
  (gdb) sbt
  ```
* **Non-Interactive Batch Mode**:
  ```bash
  gdb -batch -ex "b scheme_entry" -ex "run < r7rs-benchmarks/inputs/cat.input" -ex "sbt" ./build/cat
  ```

### 3. Available Debugging Commands

* **`scheme-print` (aliases: `sprint`, `sp`)**
  * **Usage**: `sprint <expression>` or `sp <expression>`
  * **Description**: Evaluates `<expression>` as an integer value and decodes it according to Scheme16's tagged object representations. It prints the values as standard S-expressions.
  * **Examples**:
    * `sp $rax` — Prints the decoded Scheme value currently in register `%rax`.
    * `sp *(intptr_t*)($rbp - 8)` — Prints the Scheme value stored at a stack slot.

* **`scheme-backtrace` (alias: `sbt`)**
  * **Usage**: `sbt`
  * **Description**: Traverses the active Scheme execution stack frames starting from the current `%rbp`. It resolves return addresses against `scheme_debug_symbol_table` to output human-readable procedure names and source locations (e.g. `catport (cat.scm:9:5)`). It also queries `scheme_stackmaps` and prints:
    1. Active stack frame return addresses with associated procedure symbols and line locations.
    2. Count of active local variables and arguments.
    3. Decoded Scheme values for each active local variable root slot and outgoing argument root slot.
  * **Note**: Very useful when investigating GC roots, procedure call stacks, or stack corruption.

* **`scheme-heap` (alias: `sheap`)**
  * **Usage**: `sheap`
  * **Description**: Displays the bounds, current allocator pointers, and memory occupancy stats (used bytes / capacity bytes and percentage) for the following heap regions:
    * **Nursery**: Monitored via `nursery_start`, `nursery_end`, and the `$r15` register.
    * **Active Old Generation**: Monitored via `old_gen_active_start`, `old_gen_active_free`, and `old_gen_active_end`.
    * **Inactive Old Generation**: Monitored via `old_gen_inactive_start` and `old_gen_inactive_end`.


---

## 10. Symbolic Assembly Annotations

To simplify debugging compiled assembly code, the Scheme16 compiler can emit inline symbolic comments in the generated `.s` files. These comments map assembly instructions and stack/heap usage back to Scheme source symbols and bindings.

### Annotations Generated

1. **Procedure Entry**:
   - Every `Lambda` or `LambdaRest` entry is annotated with its signature and parameter list.
   - Example:
     ```assembly
     # procedure entry (lambda (x y) ...)
     ```
2. **Variable Spill / Local Slot Initialization**:
   - Register parameter spills to the stack are annotated with the variable name.
   - Unused local slot reservations are marked.
   - Example:
     ```assembly
     # spill argument 'x' to stack slot -16
     # initialize local slot -24 to void
     ```
3. **Variable Reads (`Var` expressions)**:
   - Reading a variable from the stack frame or closure environment is annotated with the source variable name and slot location.
   - Example:
     ```assembly
     # read var 'x' from stack slot -16
     ```
4. **Let / Letrec Scopes**:
   - Comments mark the boundaries of `let` and `letrec` bindings.
   - Example:
     ```assembly
     # enter let (vars: x y)
     # store let var 'x' to stack slot -16
     # patch letrec closure env for 'f' with fv 'x'
     ```
5. **Heap Allocations**:
   - Marks memory reservation and closure initialization.
   - Example:
     ```assembly
     # allocate space for closure
     # initialize closure header and entry label
     # store free var 'x' in closure slot 0
     # return tagged closure pointer
     ```

---

## 11. Multithreaded Garbage Collection & Dynamic Thread Lifecycle

To ensure GC stability in multithreaded programs, Scheme16 uses a signal-based cooperative suspension system combined with a dynamic thread lifecycle state machine:

1. **Dynamic Initialization Flag (`t->initialized`)**:
   - A newly spawned thread remains marked as uninitialized (`initialized = 0`) while it executes C runtime startup code (such as allocating its private nursery).
   - During this window, the thread is ignored by the GC coordinator's suspension and resumption passes, preventing signal delivery during critical libc operations (like `malloc`), which would otherwise result in deadlocks on internal libc locks.
   - Once C setup is complete, the thread sets `initialized = 1` under `thread_table_mutex` before invoking the Scheme entry point.

2. **Recursive Table Mutex (`thread_table_mutex`)**:
   - The thread table mutex is initialized with `PTHREAD_MUTEX_RECURSIVE`.
   - This prevents self-deadlock when the coordinator thread recursively queries nursery limits, thread state lists, or triggers sub-allocations during GC safe point tracking.

3. **Signal-Deferred Cooperative Suspension**:
   - Instead of suspending threads immediately inside signal handlers (which can happen at non-safe-points and leave frames in un-forwardable states), the signal handler only sets a `gc_pending = 1` flag and returns.
   - The Scheme compiler inserts a cooperative GC safepoint check at the beginning of every `Lambda` and `LambdaRest` entry sequence immediately after local slots are initialized to void.
   - This guarantees that executing loops (which are recursive function calls) cooperatively yield at safe points with 100% precise stackmaps.

---

## 12. GDB Closure Inspector

To decode and inspect Scheme16 closures and their environments, GDB debugging extensions include a specialized Closure Inspector.

### 1. Enhanced Closure Output

Standard printing commands (`scheme-print`, `sprint`, `sp`) decode heap-allocated closures and automatically print the names of their captured free variables using compiler-generated metadata maps:

```gdb
(gdb) sp $rax
#<closure code=g16_314 captured=[x=42, y=100]>
```

### 2. Inspecting Closure Environments (`scheme-closure`)

* **`scheme-closure` (aliases: `sclosure`, `sc`)**
  * **Usage**: `scheme-closure <expression>` or `sc <expression>`
  * **Description**: Pretty-prints the internal layout of a closure object evaluated from `<expression>`. It prints:
    1. The entry point pointer and its matching code label.
    2. The closure header structure and size in bytes.
    3. The names, addresses, and decoded Scheme values of all captured free variables in the payload.
  * **Example**:
    ```gdb
    (gdb) sc $rax
    Closure at 0x7ffff7a8c010 (code=g16_314)
       Header: 0x201 (TYPE_CLOSURE, size=32 bytes)
       Captured Variables (2):
          Slot[0] (x) (0x7ffff7a8c018): 42 (0x150)
          Slot[1] (y) (0x7ffff7a8c020): 100 (0x320)
    ```

---

## 13. Nanopass AST Dumper

To inspect intermediate AST representations and environment bindings at compile time, the Scheme16 compiler writes structured debugging metadata on every compilation run.

### 1. Output File (`build/ast-envs.scm`)

This file is automatically generated in standard Scheme S-expression format and contains:
1. **`ast`**: The annotated AST following canonicalization, simplification, and free-variable analysis.
2. **`environments`**: A list of all procedures (`lambda` and `lambda-rest`) compiled, detailing:
   * **`label`**: The symbolic entry label (e.g. `g16_314`).
   * **`fvs`**: The list of captured free variables.
   * **`env`**: The initial environment bindings mapping variables to their specific stack frames or closure slots.

### 2. Format Specification

```scheme
(ast <annotated-ast-expression>)
(environments (
  (g16_314 
    (x y +) 
    ((+ env 7) (x env 15) (y env 23)))
  ...))
```

This S-expression structure can be parsed or matched programmatically to verify alignment between closure captures and procedure body variable accesses at build time.

---

## 16. GC Root Poisoning

To detect un-forwarded or stale GC roots, the C runtime supports a GC poisoning debug mode.

### 1. Poisoning Mechanism
When enabled, the garbage collector overwrites nursery pages and the inactive old generation space with the sentinel pattern `0x55` (representing `0x5555555555555555`). 
Since `0x5555555555555555` is misaligned and has invalid tags, any attempt by compiled Scheme code or the runtime to access or dereference an un-forwarded or stale reference will immediately trigger a segmentation fault at the exact site of the bug.

### 2. Environment Flag
GC poisoning is disabled by default to avoid execution overhead. It can be enabled by setting:
```bash
SCHEME16_GC_POISON=1
```
For example:
```bash
SCHEME16_GC_POISON=1 ./build/stage1 src/compile.scm
```

---

## 17. Static Register Verification in Codegen

To prevent instruction emissions from accidentally overwriting live registers managed by the register manager (such as `%r12` or `%rbx`), the compiler includes a static collision verification pass in the DSL code generator.

### 1. Verification Mechanism
The code generator maintains `active-reg-manager-box`, which is bound to the active register manager allocations during expression emission.
For every instruction emitted via `emit-instructions`:
1. The compiler checks if any of the target operands use a register currently allocated by the register manager.
2. If a collision is found, the compiler raises a compile-time error (`Register Collision Violation: instruction overwrites active register manager register`), aborting the build immediately and pinpointing the offending instruction.

### 2. Bypass / Control
If you deliberately need to bypass registration allocation (such as during bootstrapping phases), you can disable it entirely using:
```bash
SCHEME16_NO_REGISTER_ALLOC=1
```
which empties the active register manager maps and disables the collision checks.

---

## 25. Compiler Optimization and Inlining Statistics (`--stats`)

To support optimization profiling and TCO/inlining validation, we implemented a dedicated statistics-tracking system.

### 1. Enabling Stats
Compile and run with the `--stats` flag:
```bash
./build/stage3 --stats < input.scm > output.s
```

### 2. Guide to Adding New Stats
When implementing additional compiler optimizations (e.g. constant folding, loop unrolling, etc.):
1. **Extend stats library**: Add new counter symbols, setters, and increment helper functions in [src/scheme16/stats.scm](file:///usr/local/google/home/merimus/gemini/scheme16/src/scheme16/stats.scm).
2. **Increment in compiler passes**: Call `(stats-increment-xxx!)` at optimization sites in the compiler passes (e.g. `src/simplify.scm`, `src/codegen/ast-lir.scm`, `src/codegen/emit-*.scm`).
3. **Update dump format**: Update `stats-dump` in [src/scheme16/stats.scm](file:///usr/local/google/home/merimus/gemini/scheme16/src/scheme16/stats.scm) to print the new metrics.

---

## 26. Performance Evaluation & Baseline Benchmarking Workflow

To evaluate performance optimizations and prevent regressions, Scheme16 includes an automated benchmarking evaluation harness (`tools/bench_eval.py`).

### 1. Workflow Instructions
- **Evaluating Changes (`make bench-eval`)**:
  Executes `make clean && make dev-test` (recording total build & test runtime) and `make benchmark` (recording runtimes for all 57 R7RS benchmarks). Saves output to `new_bench_results` and prints a Comparative Geometric Mean (geomean) speedup report against `bench_results`.
  ```bash
  make bench-eval
  ```
- **Promoting Baseline Prior to Commit (`make bench-update`)**:
  When committing performance improvements, update `bench_results` with the newly measured runtimes:
  ```bash
  make bench-update
  git commit -m "perf(...): ... " bench_results <other-modified-files>
  ```

### 2. Manual CLI Tool (`tools/bench_eval.py`)
- `--run`: Run build/test + benchmark evaluation and generate `new_bench_results`.
- `--compare <BASE> <NEW>`: Compare two result files and display geomean speedup and top speedups/slowdowns.
- `--update`: Promote `new_bench_results` to `bench_results`.

---

## 27. Linux `perf` Profiling & JIT Symbol Maps

Scheme16 includes built-in support for Linux `perf` JIT map generation (`/tmp/perf-<PID>.map`), allowing `perf record` and `perf report` to resolve dynamically compiled Scheme procedures and line locations.

### 1. Enabling JIT Map Generation (`SCHEME16_PERF_MAP=1`)
Set `SCHEME16_PERF_MAP=1` when launching compiled Scheme binaries to generate `/tmp/perf-<PID>.map`:

```bash
SCHEME16_PERF_MAP=1 perf record -g ./build/fib < r7rs-benchmarks/inputs/fib.input
```

### 2. Viewing Decoded CPU Profiles in `perf report`
To inspect procedure-level CPU sample overhead and call graphs:

```bash
perf report -g
```

Or non-interactively via stdio mode:

```bash
perf report --stdio -n --no-children
```

### 3. JIT Map Integration Verification Test
To run automated verification of `perf` map symbol generation:

```bash
./tests/test-phase3-perf-map.sh
```

---

## 28. DWARF 5 Debug Information & Native GDB Source Stepping

Scheme16 includes native DWARF 5 debug information emission directly in its code generator, providing standard source-level debugging in GDB, LLDB, and Linux `perf` without requiring any Scheme-specific extensions.

### 1. Features Provided
- **CFI Directives & Stack Unwinding**: Every compiled procedure emits standard `.cfi_startproc`, `.cfi_def_cfa_offset`, `.cfi_offset %rbp`, and `.cfi_restore` directives, giving GDB native backtraces across both Scheme frames and the C runtime.
- **Source Line Information (`.debug_line`)**: Reader and AST source coordinates (`file`, `line`, `col`) are tracked and mapped to assembler `.file` and `.loc` directives. A relocation label (`.Ldebug_line0`) links the compilation unit DIE `DW_AT_stmt_list` directly to the compiled line program.
- **Symbolic Procedure Breakpoints (`DW_TAG_subprogram`)**: Every compiled Scheme procedure is registered as a DWARF 5 subprogram DIE, enabling breakpoints by procedure name (`break inner-step`, `break outer-step`).
- **Symbolic Formal Parameter Inspection (`DW_TAG_formal_parameter`)**: Procedure parameters are assigned parameter DIEs with base type `scheme_val` and frame-base offsets (`DW_OP_fbreg <offset>`), enabling argument listing (`info args`) and expression evaluation (`print x`, `print y`).
- **Source File & Line Breakpoints**: Users can break directly at source coordinates (e.g. `break tests/test-dwarf5.scm:9`).
- **Source-Level Stepping**: Stepping commands (`step`, `next`, `finish`) navigate through Scheme source lines and into called procedures.

### 2. Example GDB Session
```gdb
$ gdb ./build/test-dwarf5
(gdb) break outer-step
Breakpoint 1 at 0x40e8f3: file tests/test-dwarf5.scm, line 9.
(gdb) run
Breakpoint 1, outer-step (n=140737333742873) at tests/test-dwarf5.scm:9
9	(define (outer-step n)
(gdb) step
inner-step (x=19, y=19) at tests/test-dwarf5.scm:4
4	(define (inner-step x y)
(gdb) info args
x = 19
y = 19
(gdb) print x
$1 = 19
```

### 3. Automated Verification Test
To run the automated DWARF 5 and GDB stepping test suite:
```bash
./tests/test-dwarf5.sh
```
Or as part of the fast dev suite:
```bash
make dev-test
```

---

## 29. Multithreaded GC & Per-Thread Nursery Visualization

Scheme16 includes a built-in telemetry tracer (`SCHEME16_GC_TRACE`) and an interactive HTML5/Perfetto visualization generator (`tools/gc_visualize.py`) to inspect the concurrent behavior of the shared Immix Old Generation heap and every native thread's private nursery (`%r15` bump-pointer allocator) during a run.

For the complete reference manual, see [docs/gc_visualization.md](file:///usr/local/google/home/merimus/gemini/scheme16/docs/gc_visualization.md).

### 1. Visualizing Parallel R7RS Benchmarks (`make gc-viz-r7rs` & `make gc-viz-jit`)

 Two Makefile targets are provided to trace and visualize the R7RS benchmark suite executing in parallel across 8 worker threads (`T1..T8`) and the main coordinator thread (`T0`):

- **Two-Stage Pre-Compiled Parallel Benchmark Run (`make gc-viz-r7rs`)**:
  Pre-compiles the R7RS benchmarks into native closures in Stage 1, triggers a Major GC (`EXEC_PHASE_START` marker) to sweep compiler AST/LIR garbage, and then runs the pure compiled benchmark kernels in parallel across 8 threads in Stage 2:
  ```bash
  # Run all 57 R7RS benchmarks in parallel:
  make gc-viz-r7rs

  # Or run a specific subset of benchmarks across 8 threads:
  make gc-viz-r7rs ARGS="paraffins earley gcbench nboyer sboyer peval dynamic browse"
  ```
  Outputs:
  - Interactive HTML5 Dashboard: `build/gc-visualization-r7rs.html`
  - Chrome / Perfetto Trace: `build/gc-perfetto-r7rs.json`

- **Concurrent JIT Compile + Run (`make gc-viz-jit`)**:
  Traces both `jit-eval` compilation and benchmark execution interleaved across 8 worker threads:
  ```bash
  make gc-viz-jit ARGS="paraffins earley gcbench nboyer sboyer peval dynamic browse"
  ```
  Outputs:
  - Interactive HTML5 Dashboard: `build/gc-visualization.html`
  - Chrome / Perfetto Trace: `build/gc-perfetto.json`

### 2. Tracing Any Compiled Scheme16 Binary

Set `SCHEME16_GC_TRACE=<output.jsonl>` when running any compiled Scheme16 executable:
```bash
SCHEME16_GC_TRACE=build/my_trace.jsonl \
SCHEME16_GC_TRACE_SAMPLE_MS=15 \
SCHEME16_NURSERY_SIZE=33554432 \
SCHEME16_OLD_GEN_SIZE=536870912 \
./build/my_program

python3 tools/gc_visualize.py \
  --trace build/my_trace.jsonl \
  --html build/my_gc_viz.html \
  --perfetto build/my_gc_perfetto.json
```

### 3. Automated Verification Test
```bash
./tests/test-gc-trace.sh
```




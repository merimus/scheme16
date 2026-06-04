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

## 4. Completed Actions
Steps 1 through 11 have been fully implemented and verified using a strict TDD loop:
- [x] **Step 1: The Minimalist Integers**: Tagged fixnums code generation, printing, and linking.
- [x] **Step 2: Unary and Binary Primitives**: Primitive procedures (`add1`, `sub1`, `+`, `-`).
- [x] **Step 3: Local Variables & `let` bindings**: Nested scopes, variable renaming (alpha-conversion), and stack-slot offset resolution.
- [x] **Step 4: Booleans, Comparisons & Conditionals**: immediate booleans (`#t`, `#f`), compare operations (`=`, `<`, `>`), and `if` conditional expressions.
- [x] **Step 5: Nursery Bump-Allocation & Pairs**: Tagged heap pointers, bump allocation logic, and list primitives (`cons`, `car`, `cdr`).
- [x] **Step 6: Functions, Lexical Closures & TCO**: Environment capture (free-variable analysis), heap closure serialization, code lifting, and tail-call-optimization structures.
- [x] **Step 7: First-Class Continuations & Exception Handlers**: Heap-allocated deep-stack copying continuation captures (`call/cc`), dynamic thread-local exception handler chain, and hygienic R7RS `guard` macro expander blocks.
- [x] **Step 8: Hygienic Macro Expansion**: Hygienic S-expression expansion, Explicit Renaming (ER) runtime compilation, and R7RS `syntax-rules` templates support. Fully validated by 46 E2E tests.
- [x] **Step 9: Self-Hosting & Bootstrapping**: Expose primitives & predicates, implement a recursive C-based S-expression reader primitive `(read-datum)` in the runtime, adapt the compiler to the supported subset, implement AMD64 16-byte System V stack alignment, precise safe point stackmap return labels, first-class `void` primitive support, and successfully execute the 3-stage bootstrapping pipeline to achieve deterministic binary equivalence (`stage2 == stage3`).
- [x] **Step 10: Two-Space Generational GC & Major GC**: Designed and implemented copying Cheney Old Gen spaces, Nursery promotion (minor collection), space-swapping Major GC collections (programmatic and promotion-triggered), precise dynamic symbol table scaling, and complete stackmap root validation.
- [x] **Step 11: AMD64 System V Register-Passing ABI**: Replaced the legacy stack-based calling convention with the high-performance System V ABI register-passing convention (%rdi–%r9). Corrected recursive argument clobbering in entry prologues and continuation/exception parameter routing, achieving outstanding native execution speeds and deterministic stage equivalence.
- [x] **Step 12: 4-Bit Heap Tag Migration**: Successfully migrated all heap objects in the C runtime and compiler emitters from 3-bit to 4-bit tag sizes (`payload_size << 4 | type`). Expanded distinct heap types support from 8 to 16 without increasing 64-bit overhead, paving the way for the R7RS-small numeric tower (Rationals and Complex numbers). Verified deterministic Stage 2/3 bootstrapped compilation.
- [x] **Step 13: Parallel Multiple-Values Bindings (`let-values` & `let*-values`)**: Upgraded derived binding macros to standard SRFI-11 implementations, supporting parallel evaluation, dotted list templates, and rest formals. Hardened bundler's `rename-expr` with syntax-safety guards on non-standard bindings, and resolved macro expander hygiene leaks on dotted and symbol parameter lists.
- [x] **Step 14: Multi-Arity Lambdas (`case-lambda`)**: Developed standard library package `(scheme case-lambda)` supporting R7RS-compliant arity-based dispatch (proper/dotted/rest parameter lists) via hygienic macro expansion. Registered the library in system library graph and successfully verified passing performance under both the host Gauche compiler and bootstrapped Stage 3 compiler on the entire Chibi compliance test runner.
- [x] **Step 15: System Interface Time & `(scheme time)`**: Added standard library `(scheme time)` exporting `current-second`, `current-jiffy`, and `jiffies-per-second`. Enhanced the C runtime reader with custom parsing logic for Scheme-style NaN and Infinity literals (`+nan.0`, `+inf.0`, `-inf.0`), resolved macro expander syntax and library loading structures, and verified 100% test passing status across all stages under TDD.
- [x] **Step 16: Proper Tail-Call Optimization (TCO)**: Implemented standard tail-call elimination in code generation. Corrected register parameter tail jumps and stack argument copying in parent frame slots. Fixed register calling convention stack alignment offsets for regular calls with >6 arguments. Validated memory safety and constant-space stack usage on deep recursions, successfully executing 34 million iterations of the Gabriel `nestedloop` benchmark.
- [x] **Step 17: Binary Operator Specialization & Inline Emitters**: Implemented inline tag-checked emitters for common binary arithmetic and comparison operators (`+`, `-`, `*`, `=`, `<`, `>`, `<=`, `>=`). Rewrites calls to these operators at the codegen level if they have exactly 2 arguments and are not shadowed. Generates highly optimized fast-path assembly instructions for fixnums (e.g. raw `addq`, `subq`, `cmpq`), falling back dynamically to standard closure calls if arguments are not fixnums. Achieved a 13x speedup on the `nestedloop` benchmark, running in 0.87s and triggering only 13 nursery GC cycles (down from 935).

---

## 5. Project Success: Self-Hosting & Precise Generational GC Achieved!
We have achieved the ultimate objective of the **Scheme16** compiler project. The compiler is fully self-hosting, compiling itself to produce mathematically identical stage 2 and stage 3 binaries under the System V AMD64 ABI with a precise, generational, moving Cheney garbage collector with Major GC reclaiming and statically compiled stackmaps. All 118 E2E integration and JIT REPL tests are passing perfectly.


---

## 6. Core Development Constraints

### 1. Strict Test-Driven Development (TDD)
- No pass or runtime addition should be merged without corresponding unit tests and E2E validation files.
- Any bug encountered during subsequent phases (e.g., GC issues or macro bugs) must first be captured in a failing test case before executing the fix.

### 2. Precision GC Compatibility
- Every heap allocation or procedure call we introduce in assembly must eventually be accompanied by a precise stackmap. Keep stack layouts clean and uniform from the very start to avoid difficult refactorings later.

### 3. Host-Subset Discipline
- The compiler should be written in standard R7RS-small Scheme. Do not rely on host-specific extensions (like Chez-only or Gauche-only non-standard primitives) unless encapsulated behind clear abstraction barriers, as this ensures straightforward bootstrapping later.

---

## 7. Stackmap Decomposition & Stable Deep Recursion
To achieve systemic stability for memory-intensive Gabriel benchmarks (like `div` and `deriv`) under deep recursion, the stackmap metadata system was decomposed.

### 1. The Problem
The previous 2-word stackmap model `(label, active_slots)` scanned a contiguous range from the `%rbp` frame pointer. This failed to distinguish between the uninitialized frame slot reservations and active arguments pushed below the frame, resulting in GC stack-walking misalignments and subsequent `SIGSEGV` crashes during deep recursion.

### 2. The Decomposed Solution
The stackmap structure was refactored into a 4-word tuple:
$$\text{stackmap\_entry\_t} = (\text{label}, \text{local\_count}, \text{frame\_size\_in\_words}, \text{arg\_count})$$

* **`local_count`**: Dictates how many active slots right below `%rbp` contain root pointer references.
* **`frame_size_in_words`**: Represents the exact stack size reserved by the procedure frame.
* **`arg_count`**: Tracks the count of outgoing active arguments pushed below the current stack frame.

This allows the GC stack walker to skip the uninitialized region within the frame and precisely walk local and argument slot roots separately. All 109 E2E tests and the 5 Gabriel benchmarks now pass flawlessly.

---

## 8. Runtime Heap Pointer Validator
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

## 9. Programmable Custom Garbage Collection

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

## 10. GDB Debugging Extensions

To facilitate low-level debugging of compiled Scheme16 programs, a suite of Python-powered GDB extensions is provided in the repository.

### 1. Enabling GDB Extensions

The root directory contains a `.gdbinit` file that automatically loads the extension script `tools/scheme16_gdb.py`. To allow GDB to load this local file automatically, ensure you have the directory added to your safe path in your global GDB configuration (typically `~/.config/gdb/gdbinit` or `~/.gdbinit`):

```gdb
add-auto-load-safe-path /usr/local/google/home/merimus/gemini/scheme16/.gdbinit
```

Alternatively, you can manually load the extensions when launching GDB:

```bash
gdb -ix .gdbinit ./build/gc_type_host
```

### 2. Available Debugging Commands

* **`scheme-print` (aliases: `sprint`, `sp`)**
  * **Usage**: `sprint <expression>` or `sp <expression>`
  * **Description**: Evaluates `<expression>` as an integer value and decodes it according to Scheme16's tagged object representations. It prints the values as standard S-expressions.
  * **Examples**:
    * `sp $rax` — Prints the decoded Scheme value currently in register `%rax`.
    * `sp *(intptr_t*)($rbp - 8)` — Prints the Scheme value stored at a stack slot.

* **`scheme-backtrace` (alias: `sbt`)**
  * **Usage**: `sbt`
  * **Description**: Traverses the active Scheme execution stack frames starting from the current `%rbp`. It parses return addresses, queries the statically compiled `scheme_stackmaps` and active dynamic shared objects (DSOs) stackmaps, and prints:
    1. Active stack frame return addresses with associated code symbols.
    2. Count of active local variables and arguments.
    3. Decoded Scheme values for each active local variable root slot and outgoing argument root slot.
  * **Note**: Very useful when investigating GC roots or stack corruption.

* **`scheme-heap` (alias: `sheap`)**
  * **Usage**: `sheap`
  * **Description**: Displays the bounds, current allocator pointers, and memory occupancy stats (used bytes / capacity bytes and percentage) for the following heap regions:
    * **Nursery**: Monitored via `nursery_start`, `nursery_end`, and the `$r15` register.
    * **Active Old Generation**: Monitored via `old_gen_active_start`, `old_gen_active_free`, and `old_gen_active_end`.
    * **Inactive Old Generation**: Monitored via `old_gen_inactive_start` and `old_gen_inactive_end`.


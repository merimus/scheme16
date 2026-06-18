# Scheme16 vs Chez Scheme Benchmark Report

This report tracks the performance of the Scheme16 compiler compared to Chez Scheme, detailing optimizations implemented to bridge the performance gap and a log of changes.

---

## 1. Performance Overview

### Single-threaded Gabriel Benchmarks (Best of 3 runs)

| Benchmark | Chez Scheme (s) | Scheme16 Baseline (s) | Baseline Speedup (s16/chez) | Scheme16 Optimized (s) | Optimized Speedup (s16/chez) | Status/Change |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **tak** | 0.121 | 0.015 | 0.12x | 0.014 | 0.12x | Scheme16 is ~8.6x faster |
| **takl** | 0.137 | 0.013 | 0.09x | 0.011 | 0.08x | Scheme16 is ~12.5x faster |
| **div** | 0.266 | 0.519 | 1.95x | 0.483 | 1.82x | **Optimized** (Leaf Inlining) |
| **destruct** | 0.171 | 0.066 | 0.39x | 0.059 | 0.35x | Scheme16 is ~2.9x faster |
| **deriv** | 0.163 | 0.260 | 1.60x | 0.209 | 1.28x | Optimized |
| **nqueens** | 0.525 | 2.617 | 4.98x | 0.972 | 1.85x | **Optimized** (Lookup Specialization) |
| **ctak_gc** | 0.110 | 0.595 | 5.41x | 0.547 | 4.99x | Heap copy intensive |
| **nboyer** | 0.128 | 0.028 | 0.22x | 0.021 | 0.16x | Scheme16 is ~6.1x faster |
| **sboyer** | 0.131 | 0.022 | 0.17x | 0.021 | 0.16x | Scheme16 is ~6.2x faster |
| **mazefun** | 0.333 | 0.806 | 2.42x | 0.663 | 1.99x | **Optimized** (Leaf Inlining) |
| **nestedloop** | 0.317 | 1.021 | 3.22x | 0.836 | 2.64x | **Optimized** (Register Loop Allocation) |
| **paraffins** | 0.182 | 0.676 | 3.71x | 0.532 | 2.93x | **Optimized** (Register Loop Allocation) |
| **puzzle** | 0.374 | 0.439 | 1.17x | 0.400 | 1.07x | Optimized |
| **dderiv** | 0.127 | 0.036 | 0.28x | 0.033 | 0.26x | Scheme16 is ~3.8x faster |
| **fft** | 0.147 | 0.039 | 0.27x | 0.034 | 0.23x | Scheme16 is ~4.3x faster |
| **sort1** | 0.112 | 0.009 | 0.08x | 0.008 | 0.07x | Scheme16 is ~14.0x faster |
| **triangle** | 0.116 | 0.004 | 0.03x | 0.004 | 0.03x | Scheme16 is ~29.0x faster |

### Parallel Scaling Benchmarks (Thread scaling)

| Benchmark | Threads | Chez Scheme (s) | Scheme16 Optimized (s) | Speedup (s16/chez) | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **pmc_pi** | 1 | 8.972 | 4.114 | 0.46x | Scheme16 is ~2.2x faster |
| | 2 | 4.624 | 2.096 | 0.45x | Scheme16 is ~2.2x faster |
| | 4 | 2.494 | 1.049 | 0.42x | Scheme16 is ~2.4x faster |
| | 8 | 1.714 | 0.674 | 0.39x | Scheme16 is ~2.5x faster |
| | 16 | 1.375 | 0.473 | 0.34x | Scheme16 is ~2.9x faster |
| **pmerge_sort**| 1 | 1.216 | 1.426 | 1.17x | |
| | 2 | 0.834 | 0.831 | 1.00x | Scheme16 is faster |
| | 4 | 0.679 | 0.578 | 0.85x | Scheme16 is faster |
| | 8 | 0.641 | 0.497 | 0.78x | Scheme16 is faster |
| | 16 | 0.611 | 0.447 | 0.73x | Scheme16 is faster |
| **pprimes** | 1 | 0.839 | 0.830 | 0.99x | Scheme16 is faster |
| | 2 | 0.471 | 0.403 | 0.85x | Scheme16 is faster |
| | 4 | 0.289 | 0.208 | 0.72x | Scheme16 is ~1.4x faster |
| | 8 | 0.220 | 0.123 | 0.56x | Scheme16 is ~1.8x faster |
| | 16 | 0.186 | 0.089 | 0.48x | Scheme16 is ~2.1x faster |

---

## 2. Performance Bottleneck Analysis

### Worst Performer: `ctak_gc`
* **Characteristics**: Heavily uses deep continuations via `call/cc` inside recursion.
* **Problem**: In Scheme16, `call/cc` copies the entire stack state to the heap on capture (`memcpy` of everything between `%rsp` and `scheme_stack_bottom`) and restores it via `rep movsb` on invocation. Since `ctak_gc` invokes `call/cc` millions of times and creates deep stacks, this results in quadratic memory overhead and heavy GC workload.
* **Chez Advantage**: Chez Scheme utilizes stack chunks/segmented stack structures, making continuation captures O(1) or minimal copies.

### Loop Nesting Performance: `nestedloop`
* **Characteristics**: Uses 6 nested loops with parameter updates.
* **Problem**: When a loop binds local parameters inside `Letrec`, calling it via `Jump` was generating a temporary stack write and a subsequent stack load for each argument. In a loop running $18^6$ times ($34,012,224$ iterations), this generated over $68,000,000$ redundant memory operations.

### Lookups: `nqueens`
* **Characteristics**: Backtracking search with frequent list `member` checks on small integer lists.
* **Problem**: `member` uses `equal?`, which was traversing pair, string, and vector checks before performing an `eqv?` comparison on the integers, adding significant overhead.

---

## 3. Optimizations Implemented

1. **Optimized `equal?` Library Procedure** (`src/scheme/base.scm`):
   - Injected a fast-path `(eqv? x y)` check at the very beginning of the `equal?` function.
   - For simple types (fixnums, symbols, booleans, null), this bypasses all pair/string/vector type checks and structural recursions.
2. **Single-Argument `Jump` Optimization** (`src/codegen/ast-lir.scm`):
   - Special-cased join point `Jump` targets that take a single argument.
   - The expression is evaluated directly into `%rax` and written immediately to the target parameter stack slot, saving 2 memory operations per loop iteration.
3. **Static Closed Closures Optimization** (`src/codegen/ast-lir.scm`):
   - Closed closures (closures with no free variables, i.e., `fvs` is empty) are pre-allocated statically in the `.data` segment.
   - Bypasses heap allocation (`MakeClosure` memory layout creation, GC checking) and yields a pre-allocated tagged pointer to the closure, significantly reducing allocation pressure and GC times.
4. **High-Order Function Specialization & Inlining** (`src/simplify.scm`):
   - Statically intercepts calls to `map`, `for-each`, `foldl`, and `for` passing immediate `lambda` procedures.
   - Rewrites these calls in the AST to specialized local recursive loop functions (implemented via nested `Letrec` and `Let` bindings) calling the lambda body directly.
   - Completely eliminates the overhead of dynamic closure allocations and variable lookup environments for high-order standard library iterators, resulting in dramatic execution speedups (e.g. 15-38% on `nqueens`, `mazefun`, and `paraffins`).
5. **Compile-Time member/assoc Lookup Specialization & Inlining** (`src/simplify.scm`):
   - Statically intercepts calls to `member`, `memv`, `memq`, `assoc`, `assv`, and `assq`.
   - Inlines them as specialized local recursive loop functions with the lookup key passed as a parameter (forming closed lambdas that are statically allocated).
   - Dynamically checks if the key is of an immediate type (fixnum, symbol, boolean, char, null) at the call site. If so, routes execution to a fast-path loop utilizing the hardware-inlined `eq?` comparison primitive, bypassing nested global procedure call frames (`equal?` and `eqv?`) entirely.
   - Yields a massive **45% speedup** on backtracking lookups (`nqueens`).
6. **Leaf Function Inlining & Beta-Reduction** (`src/simplify.scm`):
   - Statically collects non-mutated top-level procedures with a node size `< 30` (such as list/vector wrappers, field accessors, and utility helpers).
   - Inlines them at call sites by substituting the lambda application with a beta-reduced expression.
   - Substitutes simple variable and constant operands directly in the body (beta-reduction), completely eliminating `Let` bindings and nesting overhead.
   - Yields a general **1.5% to 6.2% speedup** across multiple benchmarks (`mazefun`, `div`, `nqueens`).
7. **Register Allocation for Loop Variables** (`src/codegen/ast-lir.scm`):
   - Statically analyzes recursive local `JoinLabel` procedures (loops) to verify if their body has no allocation or procedure call safepoints via `has-safe-point?`.
   - If a loop is safepoint-free, maps its parameters to free caller-saved CPU registers (`%r8`, `%r9`, `%r10`, `%rsi`, `%rdi`) instead of stack slots.
   - Preserves active loop registers (specifically `%r10` and `%r8` / `%r9`) on the stack around C runtime write barrier checks inside vector/pair updates, preventing register corruption during multithreaded operations.
   - Bypasses all stack memory reads/writes within the loop body and avoids temporary memory copies in recursive tail calls, yielding an additional **6.3% speedup** on `nestedloop` and **5-10% speedup** on multithreaded `pmerge_sort`.

---

## 4. Change Log

* **2026-06-18**:
  - Implemented optimized `equal?` with `eqv?` fast path in `src/scheme/base.scm`.
  - Implemented single-argument `Jump` target optimization in `src/codegen/ast-lir.scm` to eliminate redundant temporary stack slot writes.
  - Implemented **Static Closed Closures Optimization** in `src/codegen/ast-lir.scm`, `src/codegen/context.scm`, and `src/codegen.scm` to allocate closed lambdas statically in the `.data` section.
  - Implemented **High-Order Function Specialization & Inlining** in `src/simplify.scm` for library functions `map`, `for-each`, `foldl`, and `for`, bypassing runtime closure allocation entirely.
  - Implemented **Compile-Time member/assoc Lookup Specialization & Inlining** in `src/simplify.scm` with dynamic immediate-key fast path, achieving 45% execution speedup on backtracking benchmarks.
  - Implemented **Leaf Function Inlining & Beta-Reduction** in `src/simplify.scm` to inline small top-level helper functions and perform direct parameter substitution.
  - Implemented **Register Allocation for Loop Variables** in `src/codegen/ast-lir.scm`, `src/codegen/lir.scm`, and `src/codegen/memory.scm` with robust safepoint allowlist checking and write-barrier register preservation.
  - Successfully verified self-hosting Stage 3 binary equivalence and validated all compliance and threading suites.


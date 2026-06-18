# Scheme16 vs Chez Scheme Benchmark Report

This report tracks the performance of the Scheme16 compiler compared to Chez Scheme, detailing optimizations implemented to bridge the performance gap and a log of changes.

---

## 1. Performance Overview

### Single-threaded Gabriel Benchmarks (Best of 3 runs)

| Benchmark | Chez Scheme (s) | Scheme16 Baseline (s) | Baseline Speedup (s16/chez) | Scheme16 Optimized (s) | Optimized Speedup (s16/chez) | Status/Change |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **tak** | 0.122 | 0.015 | 0.12x | 0.016 | 0.13x | Scheme16 is ~7.6x faster |
| **takl** | 0.119 | 0.013 | 0.11x | 0.013 | 0.11x | Scheme16 is ~9.1x faster |
| **div** | 0.269 | 0.519 | 1.93x | 0.492 | 1.83x | Optimized |
| **destruct** | 0.156 | 0.066 | 0.42x | 0.059 | 0.38x | Scheme16 is ~2.6x faster |
| **deriv** | 0.170 | 0.260 | 1.53x | 0.206 | 1.21x | Optimized |
| **nqueens** | 0.522 | 2.617 | 5.01x | 1.798 | 3.44x | **Optimized** (High-Order Inlining) |
| **ctak_gc** | 0.112 | 0.595 | 5.31x | 0.537 | 4.80x | Heap copy intensive |
| **nboyer** | 0.141 | 0.028 | 0.20x | 0.021 | 0.15x | Scheme16 is ~6.7x faster |
| **sboyer** | 0.128 | 0.022 | 0.17x | 0.021 | 0.16x | Scheme16 is ~6x faster |
| **mazefun** | 0.344 | 0.806 | 2.34x | 0.684 | 1.99x | **Optimized** (High-Order Inlining) |
| **nestedloop** | 0.325 | 1.021 | 3.14x | 0.850 | 2.62x | **Optimized** (Static Closed Closures) |
| **paraffins** | 0.186 | 0.676 | 3.63x | 0.570 | 3.07x | **Optimized** (High-Order Inlining) |
| **puzzle** | 0.360 | 0.439 | 1.22x | 0.388 | 1.08x | Optimized |
| **dderiv** | 0.126 | 0.036 | 0.29x | 0.035 | 0.27x | Scheme16 is ~3.6x faster |
| **fft** | 0.148 | 0.039 | 0.26x | 0.039 | 0.26x | Scheme16 is ~3.8x faster |
| **sort1** | 0.113 | 0.009 | 0.08x | 0.009 | 0.08x | Scheme16 is ~12.5x faster |
| **triangle** | 0.116 | 0.004 | 0.03x | 0.005 | 0.04x | Scheme16 is ~23x faster |

### Parallel Scaling Benchmarks (Thread scaling)

| Benchmark | Threads | Chez Scheme (s) | Scheme16 Optimized (s) | Speedup (s16/chez) | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **pmc_pi** | 1 | 9.062 | 4.104 | 0.45x | Scheme16 is ~2.2x faster |
| | 2 | 4.880 | 2.096 | 0.43x | Scheme16 is ~2.3x faster |
| | 4 | 2.672 | 1.099 | 0.41x | Scheme16 is ~2.4x faster |
| | 8 | 1.721 | 0.668 | 0.39x | Scheme16 is ~2.6x faster |
| | 16 | 1.415 | 0.483 | 0.34x | Scheme16 is ~2.9x faster |
| **pmerge_sort**| 1 | 1.207 | 1.453 | 1.20x | |
| | 2 | 0.890 | 0.869 | 0.98x | Scheme16 is faster |
| | 4 | 0.700 | 0.601 | 0.86x | Scheme16 is faster |
| | 8 | 0.631 | 0.505 | 0.80x | Scheme16 is faster |
| | 16 | 0.603 | 0.468 | 0.78x | Scheme16 is faster |
| **pprimes** | 1 | 0.816 | 0.807 | 0.99x | Scheme16 is faster |
| | 2 | 0.496 | 0.410 | 0.83x | Scheme16 is faster |
| | 4 | 0.297 | 0.223 | 0.75x | Scheme16 is ~1.3x faster |
| | 8 | 0.222 | 0.125 | 0.56x | Scheme16 is ~1.8x faster |
| | 16 | 0.191 | 0.097 | 0.51x | Scheme16 is ~2x faster |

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

---

## 4. Change Log

* **2026-06-18**:
  - Implemented optimized `equal?` with `eqv?` fast path in `src/scheme/base.scm`.
  - Implemented single-argument `Jump` target optimization in `src/codegen/ast-lir.scm` to eliminate redundant temporary stack slot writes.
  - Implemented **Static Closed Closures Optimization** in `src/codegen/ast-lir.scm`, `src/codegen/context.scm`, and `src/codegen.scm` to allocate closed lambdas statically in the `.data` section.
  - Implemented **High-Order Function Specialization & Inlining** in `src/simplify.scm` for library functions `map`, `for-each`, `foldl`, and `for`, bypassing runtime closure allocation entirely.
  - Successfully verified self-hosting Stage 3 binary equivalence and validated all compliance and threading suites.


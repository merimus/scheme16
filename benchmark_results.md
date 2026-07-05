# R7RS-Small Compiler (Scheme16) Benchmark Evaluation Matrix

This document provides a comprehensive evaluation of the **Scheme16** compiler across the full 57-benchmark R7RS-small suite. Execution times are measured under the standalone runtime (`runtime_standalone.o`) with native stackmaps and precision GC.

---

## Benchmark Results Overview

* **Total Benchmarks**: 57
* **Passing Benchmarks**: 35
* **Failing / Incomplete Benchmarks**: 22

---

## Detailed Benchmark Matrix

| Benchmark | Status | Execution Time | Notes / Details |
|---|---|---|---|
| `ack` | **PASS** | 30.39s | Gabriel benchmark (deep stack recursion) |
| `array1` | **PASS** | 18.08s | Array allocation & index manipulation |
| `browse` | **PASS** | 13.00s | Pattern matching & data structures |
| `bv2string` | **PASS** | 5.66s | Bytevector to string conversion |
| `cat` | RUNTIME_FAIL | 0.01s | Requires CLI argument / input file setup |
| `chudnovsky` | SIGSEGV | 1.75s | Requires bignum / multi-precision float |
| `compiler` | COMPILE_ERROR | 109.55s | Fixed `peek-char` export |
| `conform` | **PASS** | 21.41s | Type checker benchmark |
| `cpstak` | **PASS** | 26.72s | CPS Continuation benchmark |
| `ctak` | **PASS** | 112.58s | Dynamic continuation capture |
| `deriv` | **PASS** | 10.54s | Symbolic differentiation |
| `destruc` | **PASS** | 15.29s | Destructive list modification |
| `diviter` | **PASS** | 9.09s | Division iterative |
| `divrec` | **PASS** | 16.73s | Division recursive |
| `dynamic` | RUNTIME_FAIL | 0.01s | Dynamic binding / exception handler setup |
| `earley` | **PASS** | 12.84s | Earley parser benchmark |
| `equal` | TIMEOUT | >600.0s | Structural equality on deep graphs |
| `fft` | **PASS** | 6.57s | Fast Fourier Transform (SSE2 flonums) |
| `fib` | **PASS** | 21.62s | Fibonacci recursive |
| `fibc` | **PASS** | 154.19s | Fibonacci continuation capture |
| `fibfp` | **PASS** | 21.58s | Unboxed floating-point Fibonacci |
| `gcbench` | **PASS** | 19.59s | Tree memory allocation & GC strain |
| `graphs` | **PASS** | 20.11s | Directed graph algorithms |
| `lattice` | SIGSEGV | 1.76s | Memory access overflow |
| `matrix` | RUNTIME_FAIL | 0.01s | Requires input file |
| `maze` | **PASS** | 9.93s | Maze generation & search |
| `mazefun` | **PASS** | 16.35s | Functional maze generator |
| `mbrot` | RUNTIME_FAIL | 0.01s | Mandelbrot set benchmark |
| `mbrotZ` | COMPILE_ERROR | 1.12s | Complex literal `-1.0-0.5i` reader support |
| `mperm` | RUNTIME_FAIL | 0.44s | Remembered set overflow under heavy GC |
| `nboyer` | **PASS** | 13.79s | Boyer-Moore theorem prover |
| `nqueens` | **PASS** | 41.71s | N-Queens backtracking |
| `ntakl` | **PASS** | 24.79s | Lazy Takeuchi benchmark |
| `nucleic` | SIGSEGV | 1.73s | 3D nucleic acid structures |
| `paraffins` | **PASS** | 31.10s | Chemical paraffins enumeration |
| `parsing` | RUNTIME_FAIL | 0.01s | Requires input file |
| `peval` | COMPILE_ERROR | 4.38s | Partial evaluator |
| `pi` | RUNTIME_FAIL | 0.01s | Integer division quotient rounding |
| `pnpoly` | RUNTIME_FAIL | 0.01s | Point-in-polygon test |
| `primes` | **PASS** | 6.72s | Prime sieve algorithm |
| `puzzle` | **PASS** | 18.70s | Forest puzzle solver |
| `quicksort` | **PASS** | 14.14s | In-place vector quicksort |
| `ray` | RUNTIME_FAIL | 0.01s | Raytracer benchmark |
| `read1` | RUNTIME_FAIL | 0.01s | Interactive REPL benchmark |
| `sboyer` | **PASS** | 9.71s | Simplified Boyer benchmark |
| `scheme` | COMPILE_ERROR | 1.10s | Arity mismatch in parser |
| `simplex` | **PASS** | 41.91s | Simplex linear programming |
| `slatex` | **PASS** | 0.02s | Scheme-to-LaTeX formatter |
| `string` | SIGSEGV | 2.11s | String manipulation |
| `sum` | **PASS** | 15.03s | Fused comparison loop sum |
| `sum1` | RUNTIME_FAIL | 0.01s | Floating-point sum |
| `sumfp` | **PASS** | 12.84s | Unboxed flonum vector sum |
| `tail` | RUNTIME_FAIL | 0.01s | Bytevector-buffered line processing |
| `tak` | **PASS** | 16.80s | Takeuchi function |
| `takl` | **PASS** | 39.33s | List Takeuchi function |
| `triangl` | **PASS** | 11.11s | Triangular puzzle solver |
| `wc` | RUNTIME_FAIL | 0.01s | Word count input processing |

---

## Key Improvements & Recent Fixes

1. **R7RS Macro Expander `case` & `case-test`**: Built-in support for `case` and `case-test` macros in `src/macro.scm` resolved macro-expansion errors during benchmark bundling.
2. **Missing R7RS Standard Procedures**:
   - `vector-map`, `vector-for-each` added to `(scheme base)` (`src/scheme/base.scm` and `src/scheme/base.sld`).
   - `string<?`, `string>?`, `string<=?`, `string>=?` implemented in `(scheme base)`.
   - `peek-char` implemented in `src/scheme/port.scm` and exported in `(scheme base)`.
3. **Assembly Emitter Large Immediate Support**: Updated `src/codegen/dsl.scm` to automatically route immediate operands exceeding signed 32-bit integer bounds ($[-2^{31}, 2^{31}-1]$) through scratch register `%r11` for `addq`, `subq`, `cmpq`, `andq`, `orq`, and `xorq`.
4. **64-bit Integer Wrapping**: Integrated `wrap-int-64` in `src/codegen/dsl.scm` to safely map oversized integer literals into signed 64-bit two's complement values for x86-64 assembly generation.

---

## 3-Stage Bootstrapping Verification

* **Fixed-Point Equivalence**: Verified 100% binary equivalence between Stage 2 and Stage 3 binaries (`diff -u build/stage2.s build/stage3.s`).
* **E2E & Compliance Test Suite**: All 147 E2E parallel integration tests, REPL interactive tests, GC Valgrind tests, Native Multithreading tests, and Chibi compliance tests passed with **0 failures**.

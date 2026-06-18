# Scheme16 Compiler Performance Analysis and Optimization Roadmap

This document analyzes the current performance bottlenecks of the four target Gabriel benchmarks (`nqueens`, `ctak_gc`, `mazefun`, `nestedloop`) and proposes a roadmap of optimizations.

---

## 1. Benchmark-Specific Analyses & Bottlenecks

### 1. `nqueens`
* **Current Status**: Scheme16: `2.179s` | Chez Scheme: `0.582s` (Scheme16 is **3.75x slower**)
* **Core Characteristics**: Backtracking search using recursive loops, list traversal, and membership lookups on small integer lists.
* **Primary Bottleneck**:
  1. **Closure Allocation in High-order Calls**: Calls to `map` with local lambda expressions (like `(map (lambda (x) (- x 1)) left-diags)`) allocate closure objects on the heap. Even though these closures are short-lived, the allocation rate triggers frequent minor garbage collections.
  2. **Generic `member` Lookup**: `member` is defined in standard Scheme and uses generic `equal?` comparisons, adding type checking overhead during list element comparisons.

### 2. `ctak_gc`
* **Current Status**: Scheme16: `0.599s` | Chez Scheme: `0.119s` (Scheme16 is **5.04x slower**)
* **Core Characteristics**: Nested recursion stress-testing continuation captures (`call/cc`) and backtracking.
* **Primary Bottleneck**:
  1. **Continuation Stack Copying**: Scheme16 implements `call/cc` via deep stack copying. Every call to `call/cc` runs `memcpy` on the active stack (everything between `%rsp` and `scheme_stack_bottom`) to copy it to the heap. Because `ctak_gc` captures continuations millions of times, it creates massive heap allocation and GC pressure.

### 3. `mazefun`
* **Current Status**: Scheme16: `0.772s` | Chez Scheme: `0.365s` (Scheme16 is **2.11x slower**)
* **Core Characteristics**: Functional maze creation on matrices implemented as lists of lists. Heavy usage of nested lambdas and high-order library functions (`foldl`, `foldr`, `map`, `for`).
* **Primary Bottleneck**:
  1. **High-order Functions Closure Overhead**: Every high-order function call with a non-closed lambda expression (such as capturing the maze `cave` or current `pos`) allocates a new closure on the heap. Since these calls occur inside nested loops, they generate substantial allocation and GC overhead.

### 4. `nestedloop`
* **Current Status**: Scheme16: `0.911s` | Chez Scheme: `0.330s` (Scheme16 is **2.76x slower**)
* **Core Characteristics**: 6 nested loops executing $18^6$ ($34,012,224$) iterations.
* **Primary Bottleneck**:
  1. **Memory-bound Loop Counters**: Loop variables are currently bound to stack memory offsets rather than hardware registers. Reading and updating loop counters requires memory loads and stores (`movq offset(%rbp), %reg`) on every single iteration of the nested loop.

---

## 2. Proposed Optimization Strategies

Below is a comparison of optimization strategies, sorted by their potential impact and implementation difficulty.

### Strategy A: High-Order Function Specialization & Inlining
* **Description**: Identify calls to standard high-order procedures (`map`, `for-each`, `foldl`, `foldr`) where the function argument is a literal lambda expression, and compile them directly into specialized recursive local procedures (loops), inlining the lambda body.
* **Pros**:
  - Completely eliminates closure allocations and closure-call overhead for these calls.
  - Substantially improves performance of list-heavy functional code (`nqueens` and `mazefun`).
* **Cons**:
  - Increases compilation code size slightly due to specialized loop generation.
* **Difficulty**: **Medium-High**. Requires a static analysis and rewriting pass during AST simplification.

### Strategy B: Register Allocation for Loop Variables (and Local Variables)
* **Description**: Map frequently accessed local variables and loop counters (managed in `Let` or `Letrec`) to hardware registers (such. as `%rbx`, `%r12`, `%r13`, `%r14`) instead of stack memory offsets.
* **Pros**:
  - Eliminates millions of redundant load/store memory operations.
  - Dramatically improves execution speed of loop-bound benchmarks (`nestedloop`).
* **Cons**:
  - Requires a robust register allocator (e.g. linear scan or graph coloring).
  - Must cooperate with precise stackmaps (if a register contains a heap root, it must be reported in stackmaps or spilled before safe points).
* **Difficulty**: **Very High**.

### Strategy C: Library Function Specialization (e.g. `member` -> `memv`/`memq`)
* **Description**: Specialize standard lookups like `member` to `memv` or `memq` at compile time when the element compared is known to be an integer, symbol, or boolean.
* **Pros**:
  - Easy to implement.
  - Reduces comparison overhead for simple types.
* **Cons**:
  - Modest performance gains compared to Strategy A and B.
* **Difficulty**: **Low**.

### Strategy D: Stack Chunks (Segmented Stack) for O(1) Continuations
* **Description**: Refactor the C runtime and compiler backend to support segmented stack chunks rather than a single contiguous memory stack.
* **Pros**:
  - Brings continuation captures (`call/cc`) down to O(1) or minimal copying overhead.
  - Matches Chez Scheme's continuation performance (`ctak_gc`).
* **Cons**:
  - Extremely invasive change. Requires rewriting the compiler's stack layout, register spilling, stackmaps, GC stack walking, and thread coordination.
* **Difficulty**: **Extremely High**.

---

## 3. Recommended Roadmap & Next Steps

We recommend executing the optimizations in the following order to maximize performance gains while maintaining stability:

```mermaid
graph TD
    A[Step 1: Specialized lookups member/assoc] -->|Low Risk / Medium Gain| B[Step 2: High-Order Function Specialization/Inlining]
    B -->|Medium Risk / High Gain| C[Step 3: Register Allocation for Loop Variables]
    C -->|High Risk / Benchmark Specific| D[Step 4: Segmented Stack / Stack Chunks]
```

1. **Step 1 (Strategy C)**: Implement compile-time specialization of standard lookup functions (`member`, `assoc`) to `memv`/`memq` when the element type is statically known or restricted.
2. **Step 2 (Strategy A)**: Implement a micropass for High-Order Function Specialization/Inlining (targeting `map`, `foldl`, `foldr` with inline lambdas). This will optimize both `nqueens` and `mazefun`.
3. **Step 3 (Strategy B)**: Introduce a register allocator pass targeting loop variables in `Letrec`/`Let` to optimize `nestedloop`.

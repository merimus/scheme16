# Scheme16 Multithreaded GC & Per-Thread Nursery Visualization Guide

This guide explains how to capture, visualize, and analyze garbage collection and per-thread nursery allocation traces in Scheme16—both for the parallel R7RS benchmark suite and for any standalone multithreaded Scheme16 binary.

---

## 1. Quick Start: Visualizing Parallel R7RS Benchmarks

Scheme16 provides two build targets in [Makefile](file:///usr/local/google/home/merimus/gemini/scheme16/Makefile) powered by [tools/jit-bench-driver.scm](file:///usr/local/google/home/merimus/gemini/scheme16/tools/jit-bench-driver.scm) and [tools/gc_visualize.py](file:///usr/local/google/home/merimus/gemini/scheme16/tools/gc_visualize.py). Both spawn up to 8 native OS worker threads (`T1..T8`) alongside the coordinator thread (`T0`).

### Option A: Pure Parallel Benchmark Execution (`make gc-viz-r7rs`) — *Recommended*

In `--precompile` mode, the driver first compiles the R7RS benchmarks into native x86-64 closures (`Stage 1: precompile`), runs `(collect-garbage 'major)` to reclaim all temporary compiler AST/LIR structures, emits an `EXEC_PHASE_START` marker, and then executes only the compiled benchmark kernels concurrently across the 8 worker threads (`Stage 2: run`).

```bash
# Run a selected group of 8 GC-intensive R7RS benchmarks in parallel:
make gc-viz-r7rs ARGS="paraffins earley gcbench nboyer sboyer peval dynamic browse"

# Or run the entire 57-benchmark R7RS suite in parallel:
make gc-viz-r7rs
```

**Generated Outputs:**
- **JSONL Telemetry Log**: `build/gc_trace_r7rs.jsonl`
- **Interactive HTML5 Dashboard**: [build/gc-visualization-r7rs.html](file:///usr/local/google/home/merimus/gemini/scheme16/build/gc-visualization-r7rs.html)
- **Perfetto / Chrome Trace**: `build/gc-perfetto-r7rs.json`

### Option B: Interleaved JIT Compilation + Execution (`make gc-viz-jit`)

In standard mode, each worker thread compiles and immediately runs each benchmark via `jit-eval`. Use this mode when you want to observe combined compiler (`compile`) + benchmark (`run`) memory pressure across threads:

```bash
make gc-viz-jit ARGS="paraffins earley gcbench nboyer sboyer peval dynamic browse"
```

**Generated Outputs:**
- **JSONL Telemetry Log**: `build/gc_trace_jit.jsonl`
- **Interactive HTML5 Dashboard**: `build/gc-visualization.html`
- **Perfetto / Chrome Trace**: `build/gc-perfetto.json`

---

## 2. Tracing Any Standalone Scheme16 Program

Every binary linked against the Scheme16 C runtime (`build/runtime.o` or `build/runtime_standalone.o`) includes the telemetry engine in [runtime/gc.c](file:///usr/local/google/home/merimus/gemini/scheme16/runtime/gc.c).

### Environment Variables

| Environment Variable | Default | Description |
| :--- | :--- | :--- |
| `SCHEME16_GC_TRACE` | *(disabled)* | File path for JSONL telemetry output (e.g. `build/gc_trace.jsonl`). Zero overhead when unset. |
| `SCHEME16_GC_TRACE_SAMPLE_MS` | `15` | Background sampling interval in milliseconds (`0` to record only at GC and phase boundaries). |
| `SCHEME16_NURSERY_SIZE` | `16777216` (16 MB) | Initial per-thread private nursery size in bytes. Threads dynamically double up to 64 MB under high promotion rates. |
| `SCHEME16_OLD_GEN_SIZE` | `536870912` (512 MB) | Initial shared Immix Old Generation capacity in bytes. |
| `SCHEME16_MAX_OLD_GEN_SIZE` | `8589934592` (8 GB) | Maximum size to which the Immix Old Generation can double during compacting resizes. |

### Example: Tracing a Custom Binary and Generating the Dashboard

```bash
# 1. Run the binary with GC tracing enabled
SCHEME16_GC_TRACE=build/custom_trace.jsonl \
SCHEME16_GC_TRACE_SAMPLE_MS=10 \
SCHEME16_NURSERY_SIZE=16777216 \
SCHEME16_OLD_GEN_SIZE=268435456 \
./build/test-threads

# 2. Convert the JSONL trace into an interactive HTML5 dashboard & Perfetto trace
python3 tools/gc_visualize.py \
  --trace build/custom_trace.jsonl \
  --html build/custom-gc-viz.html \
  --perfetto build/custom-gc-perfetto.json
```

### Annotating Custom Workload Phases from Scheme Code

To label thread swimlanes and attribute promotions to specific tasks in your own Scheme programs, call the exported C runtime helper `scheme_gc_trace_phase` via `%foreign-call`:

```scheme
(define (trace-phase! worker-id task-name phase-name)
  (%foreign-call "scheme_gc_trace_phase"
                 '(scheme-val scheme-val scheme-val)
                 'scheme-val
                 worker-id task-name phase-name))

;; Example inside a worker thread:
(trace-phase! 1 "matrix-multiply" "run")
(run-matrix-kernel)
(trace-phase! 1 "idle" "idle")
```

---

## 3. Navigating the Interactive HTML5 Dashboard

Open `build/gc-visualization-r7rs.html` (or `build/gc-visualization.html`) in any modern browser. All four panels are synchronized to a single **Playhead Cursor (`t_ms`)** and **Selected GC Cycle**:

### Top Transport & Scrubber Bar
- **`▶ Play` / `⏸ Pause`**: Animates the playhead continuously across the run, updating every thread's live nursery fill bar and the spatial Immix block heatmap in real time.
- **`⏮ Prev GC` / `⏭ Next GC`**: Steps the playhead directly from one GC cycle to the next so you can inspect the exact before/after state of every collection.
- **`Full Run` vs `Pure Parallel Execution Window`**: When `--precompile` (`make gc-viz-r7rs`) is used, clicking **`Pure Parallel Execution Window`** zooms all time-series charts past the pre-compilation stage (`EXEC_PHASE_START`) to focus exclusively on the concurrent benchmark execution window.
- **Direct Canvas Clicking**: Clicking anywhere on the Swimlane, Sawtooth, or Immix Old-Gen charts jumps the playhead directly to that timestamp.

### Panel 1: Parallel Worker Thread Swimlanes (`T0..T8`) & STW Pause Overlay
- Displays horizontal execution tracks for `T0 Main` and `T1..T8 Work`.
- **Translucent / Outline Blocks (`comp`)**: Indicates the thread is compiling Scheme source to native code.
- **Solid Vibrant Blocks (`run`)**: Indicates the thread is executing the compiled benchmark kernel.
- **Vertical Amber Bands (`MINOR`) & Red Bands (`MAJOR_IMMIX` / `MAJOR_COMPACT`)**: Represent Stop-The-World (STW) GC pauses across all threads. The currently selected GC cycle is outlined in white.

### Panel 2: Per-Thread Private Nurseries (Live Gauges & Sawtooth Waves)
- **Left Column (Live Thread Nursery Cards at Playhead)**:
  - Displays each thread `T0..T8`, its active benchmark and phase badge, and a live fill bar (`Used MB / Capacity MB`).
  - When the playhead is positioned at a GC cycle, each thread's bar splits into:
    - **Orange (`Promoted to Old Gen`)**: Live bytes copied from that thread's nursery into the shared Immix heap (`t->bytes_promoted_this_cycle`).
    - **Green (`Reclaimed Ephemeral Garbage`)**: Dead young objects reclaimed in place (`used_before - promoted`).
  - **`TRIGGERED` Badge (Red)**: Highlights the exact worker thread whose nursery exhaustion triggered the collection (`t == current_thread_descriptor`), showing how full the *other* 7 preempted worker threads' nurseries were (`0%–95%`) when stopped at their cooperative safepoints.
  - **`DOUBLED` Badge (Purple)**: Indicates that the collector dynamically doubled that thread's nursery capacity (`16 MB` $\rightarrow$ `32 MB` $\rightarrow$ `64 MB`) at the end of the cycle because its promotion ratio exceeded 30% twice consecutively.
- **Right Column (Synchronized Multi-Lane Nursery Sawtooth Stack)**:
  - Plots the continuous sawtooth allocation curve (`used_mb`) for every worker thread (`T1..T8`), overlaid with orange promotion spikes and red trigger dots at each GC.

### Panel 3: Shared Immix Old-Gen Trajectory & 2D Spatial Block Heatmap
- **Top Chart**: Plots the live occupied bytes in the shared Immix Old Generation across the run, showing steady promotion growth during Minor GCs and sharp drops during Major Immix mark-and-sweep collections.
- **Bottom 64-Cell Spatial Block Heatmap**:
  - Visualizes the physical 32 KB blocks (`128 lines × 256 B` per block) of the Immix heap at the currently selected GC cycle:
    - **Slate (`0%`)**: Free blocks (`IMMIX_BLOCK_FREE`).
    - **Blue / Cyan / Teal (`1%–94%`)**: Partially occupied recyclable blocks (`IMMIX_BLOCK_RECYCLABLE`) with holes available for medium/small object promotion.
    - **Bright Emerald (`95%–100%`)**: Fully occupied blocks (`IMMIX_BLOCK_FULL`).
  - Toggle between **`Active Wavefront`** (zoomed to `0 .. immix_highest_used_block` for high-resolution inspection of fragmentation and holes) and **`Full Capacity`** (spanning the entire reserved `old_gen_size`).

### Panel 4: R7RS Benchmark GC & Promotion Attribution Table
- Ranks all executed benchmarks by total bytes promoted (`Promoted (Run)` vs `Promoted (Comp)`), number of Minor/Major GCs triggered, compile/run durations, and cumulative STW pause time.
- **Click any benchmark row** to jump the timeline playhead directly to the middle of that benchmark's execution window.

---

## 4. Viewing in Perfetto UI (`ui.perfetto.dev`) or `chrome://tracing`

In addition to the standalone HTML5 dashboard, `tools/gc_visualize.py` exports a standard Trace Event Format file (`build/gc-perfetto-r7rs.json` or `build/gc-perfetto.json`):

1. Open [https://ui.perfetto.dev](https://ui.perfetto.dev) (or `chrome://tracing` in Chromium-based browsers).
2. Click **Open trace file** and select `build/gc-perfetto-r7rs.json`.
3. Use `W`/`A`/`S`/`D` to zoom into sub-millisecond slices of each worker thread (`T0..T8`), inspect counter tracks (`Immix Old Gen (MB)` and `T1..T8 Nursery (MB)`), and measure exact pause durations.

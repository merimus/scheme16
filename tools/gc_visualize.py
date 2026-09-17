#!/usr/bin/env python3
"""
Scheme16 Multithreaded GC & Per-Thread Nursery Visualizer (tools/gc_visualize.py)

Reads a JSONL telemetry trace produced by `SCHEME16_GC_TRACE=<path>` and generates:
1. An interactive, standalone HTML5 dashboard (`--html <output.html>`) with:
   - Parallel Thread Benchmark Swimlanes (Compile vs Run phases + STW GC bands)
   - Synchronized Per-Thread Nursery Sawtooth Curves & Live Playhead Gauges
   - Shared Immix Old-Generation Trajectory & 2D Spatial Block Heatmap
   - Per-Benchmark GC Attribution & Promotion Ranking Table
   - Interactive Time Scrubber, Playback Controls, and GC Cycle Stepper
2. A Chrome Tracing / Perfetto JSON file (`--perfetto <output.json>`) for `ui.perfetto.dev`.
"""

import argparse
import json
import math
import os
import sys
from collections import defaultdict


def load_trace(trace_path):
    init_info = {
        "old_gen_size": 536870912,
        "old_gen_max_size": 8589934592,
        "nursery_size": 16777216,
        "immix_block_size": 32768,
        "immix_block_count": 16384,
    }
    samples = []
    gc_events = []
    phase_events = []
    shutdown_info = {}
    max_ts_ms = 0.0
    max_tid = 0

    with open(trace_path, "r", encoding="utf-8") as f:
        for line_num, raw_line in enumerate(f, 1):
            line = raw_line.strip()
            if not line:
                continue
            try:
                rec = json.loads(line)
            except json.JSONDecodeError:
                continue

            ev = rec.get("event")
            ts = rec.get("ts_ms", rec.get("ts_end_ms", 0.0))
            if ts > max_ts_ms:
                max_ts_ms = ts

            if ev == "init":
                init_info.update(rec)
            elif ev == "sample":
                samples.append(rec)
                for t in rec.get("threads", []):
                    if t.get("tid", 0) > max_tid:
                        max_tid = t["tid"]
            elif ev == "phase":
                phase_events.append(rec)
                if rec.get("tid", 0) > max_tid:
                    max_tid = rec["tid"]
            elif ev == "gc":
                gc_events.append(rec)
                for t in rec.get("threads", []):
                    if t.get("tid", 0) > max_tid:
                        max_tid = t["tid"]
            elif ev == "shutdown":
                shutdown_info = rec

    # Build swimlane intervals per thread from phase_events
    # Each thread has sequential phase changes
    by_tid = defaultdict(list)
    markers = []
    for pev in sorted(phase_events, key=lambda x: x.get("ts_ms", 0.0)):
        tid = pev.get("tid", 0)
        if pev.get("phase") == "marker":
            markers.append(pev)
        by_tid[tid].append(pev)

    swimlanes = []
    for tid, evs in sorted(by_tid.items()):
        for i, cur in enumerate(evs):
            bench = cur.get("bench", "idle")
            phase = cur.get("phase", "idle")
            if bench in ("idle", "unknown", "main") or phase in ("idle", "marker", "coord"):
                continue
            t0 = cur.get("ts_ms", 0.0)
            t1 = evs[i + 1].get("ts_ms", max_ts_ms) if i + 1 < len(evs) else max_ts_ms
            if t1 < t0:
                t1 = t0
            swimlanes.append({
                "tid": tid,
                "bench": bench,
                "phase": phase,
                "start_ms": round(t0, 3),
                "end_ms": round(t1, 3),
                "duration_ms": round(t1 - t0, 3),
            })

    # Attribute GC statistics to benchmarks
    bench_stats = defaultdict(lambda: {
        "bench": "",
        "tid": 0,
        "compile_ms": 0.0,
        "run_ms": 0.0,
        "gcs_triggered": 0,
        "minor_triggered": 0,
        "major_triggered": 0,
        "promoted_bytes_run": 0,
        "promoted_bytes_compile": 0,
        "nursery_used_sum": 0,
        "gc_participations": 0,
        "stw_pause_ms": 0.0,
        "max_nursery_cap": 0,
    })

    for sl in swimlanes:
        b = sl["bench"]
        bs = bench_stats[b]
        bs["bench"] = b
        bs["tid"] = sl["tid"]
        if sl["phase"] in ("compile", "precompile"):
            bs["compile_ms"] += sl["duration_ms"]
        elif sl["phase"] == "run":
            bs["run_ms"] += sl["duration_ms"]

    for g in gc_events:
        trig_b = g.get("trigger_bench", "")
        if trig_b and trig_b not in ("main", "idle", "unknown"):
            bs = bench_stats[trig_b]
            bs["bench"] = trig_b
            bs["gcs_triggered"] += 1
            if g.get("type") in ("MINOR", "LOCAL_MINOR"):
                bs["minor_triggered"] += 1
            else:
                bs["major_triggered"] += 1
            bs["stw_pause_ms"] += g.get("pause_ms", 0.0)

        for t in g.get("threads", []):
            tb = t.get("bench", "")
            tp = t.get("phase", "")
            if tb and tb not in ("main", "idle", "unknown"):
                bs = bench_stats[tb]
                bs["bench"] = tb
                bs["gc_participations"] += 1
                bs["nursery_used_sum"] += t.get("used_before", 0)
                if t.get("cap_after", 0) > bs["max_nursery_cap"]:
                    bs["max_nursery_cap"] = t.get("cap_after", 0)
                if tp == "run":
                    bs["promoted_bytes_run"] += t.get("promoted", 0)
                else:
                    bs["promoted_bytes_compile"] += t.get("promoted", 0)

    bench_summary = sorted(
        bench_stats.values(),
        key=lambda x: (x["promoted_bytes_run"] + x["promoted_bytes_compile"], x["gcs_triggered"]),
        reverse=True,
    )

    return {
        "init": init_info,
        "shutdown": shutdown_info,
        "max_ts_ms": round(max_ts_ms, 3),
        "max_tid": max_tid,
        "markers": markers,
        "swimlanes": swimlanes,
        "samples": samples,
        "gc_events": gc_events,
        "bench_summary": bench_summary,
    }


def export_perfetto(data, out_path):
    events = []
    # Process / thread names
    events.append({
        "name": "process_name", "ph": "M", "pid": 1, "tid": 0,
        "args": {"name": "Scheme16 Runtime"}
    })
    for tid in range(0, data["max_tid"] + 1):
        tname = "T0 (Main Coordinator)" if tid == 0 else f"T{tid} (Worker Thread)"
        events.append({
            "name": "thread_name", "ph": "M", "pid": 1, "tid": tid,
            "args": {"name": tname}
        })

    # Swimlane blocks
    for sl in data["swimlanes"]:
        events.append({
            "name": f"{sl['bench']} ({sl['phase']})",
            "cat": f"benchmark,{sl['phase']}",
            "ph": "X",
            "pid": 1,
            "tid": sl["tid"],
            "ts": int(sl["start_ms"] * 1000),
            "dur": max(1, int(sl["duration_ms"] * 1000)),
            "args": {"bench": sl["bench"], "phase": sl["phase"]},
        })

    # GC events on all threads (or coordinator track)
    for g in data["gc_events"]:
        events.append({
            "name": f"GC #{g['cycle']} ({g['type']})",
            "cat": "gc",
            "ph": "X",
            "pid": 1,
            "tid": g.get("trigger_tid", 0),
            "ts": int(g["ts_start_ms"] * 1000),
            "dur": max(1, int(g["pause_ms"] * 1000)),
            "args": {
                "cycle": g["cycle"],
                "type": g["type"],
                "trigger_bench": g.get("trigger_bench"),
                "promoted_mb": round(g.get("bytes_promoted_total", 0) / (1024 * 1024), 2),
                "old_gen_after_mb": round(g.get("old_gen_after", 0) / (1024 * 1024), 2),
            },
        })

    # Counter tracks for nurseries and Old Gen
    for s in data["samples"]:
        ts_us = int(s["ts_ms"] * 1000)
        events.append({
            "name": "Immix Old Gen (MB)",
            "ph": "C",
            "pid": 1,
            "ts": ts_us,
            "args": {"Used MB": round(s.get("old_gen_used", 0) / (1024 * 1024), 2)},
        })
        for t in s.get("threads", []):
            events.append({
                "name": f"T{t['tid']} Nursery (MB)",
                "ph": "C",
                "pid": 1,
                "ts": ts_us,
                "args": {"Used MB": round(t.get("used", 0) / (1024 * 1024), 2)},
            })

    with open(out_path, "w", encoding="utf-8") as f:
        json.dump({"traceEvents": events}, f)


HTML_TEMPLATE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<title>Scheme16 Multithreaded GC & Nursery Visualizer</title>
<style>
  :root {
    --bg: #0b0f17;
    --panel: #131a27;
    --panel-alt: #182132;
    --border: #26334d;
    --text: #e2e8f0;
    --muted: #8b9bb4;
    --accent: #38bdf8;
    --minor-gc: #f59e0b;
    --major-gc: #ef4444;
    --promoted: #f97316;
    --reclaimed: #10b981;
    --immix-free: #1e293b;
    --immix-rec: #06b6d4;
    --immix-full: #10b981;
  }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    background: var(--bg);
    color: var(--text);
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "JetBrains Mono", monospace;
    font-size: 13px;
    line-height: 1.4;
    padding: 14px;
    overflow-x: hidden;
  }
  header {
    display: flex;
    justify-content: space-between;
    align-items: center;
    background: var(--panel);
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 12px 18px;
    margin-bottom: 12px;
  }
  .title-group h1 {
    font-size: 17px;
    font-weight: 700;
    color: #fff;
    letter-spacing: -0.3px;
  }
  .title-group p {
    color: var(--muted);
    font-size: 12px;
  }
  .kpi-strip {
    display: flex;
    gap: 16px;
  }
  .kpi-box {
    background: var(--panel-alt);
    border: 1px solid var(--border);
    border-radius: 6px;
    padding: 6px 12px;
    text-align: right;
  }
  .kpi-box .lbl { font-size: 10px; color: var(--muted); text-transform: uppercase; }
  .kpi-box .val { font-size: 15px; font-weight: 700; color: var(--accent); }

  /* Transport & Scrubber Bar */
  .scrubber-bar {
    position: sticky;
    top: 6px;
    z-index: 100;
    background: rgba(19, 26, 39, 0.95);
    backdrop-filter: blur(8px);
    border: 1px solid var(--accent);
    border-radius: 8px;
    padding: 10px 16px;
    margin-bottom: 12px;
    display: flex;
    align-items: center;
    gap: 12px;
    box-shadow: 0 8px 24px rgba(0,0,0,0.5);
  }
  button.btn {
    background: var(--panel-alt);
    color: var(--text);
    border: 1px solid var(--border);
    border-radius: 5px;
    padding: 5px 10px;
    cursor: pointer;
    font-size: 12px;
    font-weight: 600;
    transition: all 0.12s;
  }
  button.btn:hover { border-color: var(--accent); color: #fff; }
  button.btn.active { background: var(--accent); color: #0b0f17; border-color: var(--accent); }
  .time-slider-wrap {
    flex: 1;
    display: flex;
    align-items: center;
    gap: 10px;
  }
  input[type=range]#timeSlider {
    flex: 1;
    accent-color: var(--accent);
    cursor: pointer;
  }
  .time-readout {
    font-family: "JetBrains Mono", monospace;
    font-size: 13px;
    font-weight: 700;
    min-width: 195px;
    text-align: right;
    color: #fff;
  }

  .panel {
    background: var(--panel);
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 12px 14px;
    margin-bottom: 12px;
  }
  .panel-header {
    display: flex;
    justify-content: space-between;
    align-items: center;
    margin-bottom: 8px;
    padding-bottom: 6px;
    border-bottom: 1px solid var(--border);
  }
  .panel-header h2 {
    font-size: 13px;
    font-weight: 700;
    text-transform: uppercase;
    letter-spacing: 0.4px;
    color: #cbd5e1;
  }
  .legend {
    display: flex;
    gap: 14px;
    font-size: 11px;
    color: var(--muted);
    align-items: center;
  }
  .dot {
    display: inline-block;
    width: 10px;
    height: 10px;
    border-radius: 2px;
    margin-right: 4px;
    vertical-align: middle;
  }

  .grid-2col {
    display: grid;
    grid-template-columns: 420px 1fr;
    gap: 14px;
  }
  .grid-bottom {
    display: grid;
    grid-template-columns: 1.1fr 0.9fr;
    gap: 14px;
  }

  /* Live Thread Nursery Bars */
  .nursery-cards {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .nursery-row {
    background: var(--panel-alt);
    border: 1px solid var(--border);
    border-radius: 6px;
    padding: 6px 10px;
  }
  .nursery-row.triggered {
    border-color: var(--major-gc);
    box-shadow: inset 0 0 0 1px var(--major-gc);
  }
  .nursery-row-top {
    display: flex;
    justify-content: space-between;
    align-items: center;
    font-size: 11px;
    margin-bottom: 4px;
  }
  .tid-badge {
    font-weight: 700;
    color: #fff;
    background: #1e293b;
    padding: 1px 6px;
    border-radius: 4px;
    margin-right: 6px;
  }
  .bench-badge {
    font-weight: 600;
    padding: 1px 6px;
    border-radius: 4px;
    font-size: 11px;
  }
  .trig-tag {
    background: var(--major-gc);
    color: #fff;
    font-size: 9px;
    font-weight: 800;
    padding: 1px 5px;
    border-radius: 3px;
    margin-left: 5px;
  }
  .progress-outer {
    width: 100%;
    height: 14px;
    background: #090d14;
    border-radius: 4px;
    overflow: hidden;
    position: relative;
    border: 1px solid #1e293b;
  }
  .progress-fill {
    height: 100%;
    background: linear-gradient(90deg, #0284c7, #38bdf8);
    transition: width 0.06s linear;
  }
  .progress-promoted {
    position: absolute;
    top: 0;
    left: 0;
    height: 100%;
    background: var(--promoted);
    opacity: 0.92;
  }
  .progress-reclaimed {
    position: absolute;
    top: 0;
    height: 100%;
    background: var(--reclaimed);
    opacity: 0.75;
  }

  /* Spatial Immix Heatmap Grid */
  .heatmap-grid {
    display: grid;
    grid-template-columns: repeat(16, 1fr);
    gap: 3px;
    margin-top: 8px;
  }
  .hm-cell {
    height: 22px;
    border-radius: 3px;
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 9px;
    font-weight: 700;
    color: rgba(255,255,255,0.85);
    border: 1px solid rgba(255,255,255,0.06);
  }

  /* Attribution Table */
  .table-wrap {
    max-height: 360px;
    overflow-y: auto;
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 11.5px;
  }
  th, td {
    padding: 6px 8px;
    text-align: right;
    border-bottom: 1px solid var(--border);
  }
  th:first-child, td:first-child { text-align: left; }
  th {
    position: sticky;
    top: 0;
    background: var(--panel-alt);
    color: var(--muted);
    font-size: 10.5px;
    text-transform: uppercase;
  }
  tr:hover td { background: rgba(56, 189, 248, 0.07); cursor: pointer; }

  canvas {
    width: 100%;
    display: block;
    cursor: crosshair;
  }
  .tooltip {
    position: fixed;
    pointer-events: none;
    background: rgba(11, 15, 23, 0.96);
    border: 1px solid var(--accent);
    border-radius: 6px;
    padding: 8px 10px;
    font-size: 11.5px;
    color: #fff;
    z-index: 999;
    display: none;
    box-shadow: 0 6px 20px rgba(0,0,0,0.6);
  }
</style>
</head>
<body>

<header>
  <div class="title-group">
    <h1>Scheme16 Multithreaded GC & Per-Thread Nursery Visualizer</h1>
    <p>Generational Immix Collector + Per-Thread Private Nurseries (`%r15` Bump Allocator & Cooperative `SIGUSR1` Safepoints)</p>
  </div>
  <div class="kpi-strip" id="kpiStrip"></div>
</header>

<div class="scrubber-bar">
  <button class="btn" id="btnPlay">▶ Play</button>
  <button class="btn" id="btnPrevGc" title="Step to Previous GC Cycle">⏮ Prev GC</button>
  <button class="btn" id="btnNextGc" title="Step to Next GC Cycle">⏭ Next GC</button>
  <button class="btn active" id="btnZoomAll">Full Run</button>
  <button class="btn" id="btnZoomExec" style="display:none;">Pure Parallel Execution Window</button>
  <div class="time-slider-wrap">
    <input type="range" id="timeSlider" min="0" max="1000" step="1" value="0">
  </div>
  <div class="time-readout" id="timeReadout">t = 0.000 s</div>
</div>

<!-- PANEL 1: SWIMLANES -->
<div class="panel">
  <div class="panel-header">
    <h2>1. Parallel Worker Thread Swimlanes (`T0..T8`) & Stop-The-World GC Pause Overlay</h2>
    <div class="legend">
      <span><i class="dot" style="background:#38bdf8;opacity:0.45;border:1px dashed #fff"></i>JIT Compile Phase</span>
      <span><i class="dot" style="background:#38bdf8"></i>Benchmark Kernel Run Phase</span>
      <span><i class="dot" style="background:#f59e0b"></i>Minor GC Pause (Nursery $\rightarrow$ Immix)</span>
      <span><i class="dot" style="background:#ef4444"></i>Major Immix Mark-Sweep / Resize</span>
    </div>
  </div>
  <canvas id="swimlaneCanvas" height="225"></canvas>
</div>

<!-- PANEL 2: PER-THREAD NURSERIES -->
<div class="panel">
  <div class="panel-header">
    <h2>2. Per-Thread Private Nurseries: Live State at Playhead & Synchronized Sawtooth Allocation Waves</h2>
    <div class="legend">
      <span><i class="dot" style="background:#38bdf8"></i>Live Nursery Fill (MB)</span>
      <span><i class="dot" style="background:#f97316"></i>Promoted to Old Gen (MB)</span>
      <span><i class="dot" style="background:#10b981"></i>Reclaimed Ephemeral Garbage (MB)</span>
      <span><i class="dot" style="background:#ef4444"></i>Triggering Thread</span>
    </div>
  </div>
  <div class="grid-2col">
    <div class="nursery-cards" id="nurseryCards"></div>
    <div>
      <canvas id="sawtoothCanvas" height="390"></canvas>
    </div>
  </div>
</div>

<!-- PANEL 3 & 4: IMMIX OLD GEN & ATTRIBUTION -->
<div class="grid-bottom">
  <div class="panel">
    <div class="panel-header">
      <h2>3. Shared Immix Old-Gen Trajectory & 2D Spatial Block Heatmap (32KB Blocks)</h2>
      <div>
        <button class="btn active" id="btnHmActive" style="padding:2px 8px;font-size:11px;">Active Wavefront</button>
        <button class="btn" id="btnHmFull" style="padding:2px 8px;font-size:11px;">Full Capacity</button>
      </div>
    </div>
    <canvas id="oldGenCanvas" height="175"></canvas>
    <div style="display:flex;justify-content:space-between;align-items:center;margin-top:10px;font-size:11.5px;color:var(--muted);" id="immixStatsBar">
    </div>
    <div class="heatmap-grid" id="heatmapGrid"></div>
  </div>

  <div class="panel">
    <div class="panel-header">
      <h2>4. R7RS Benchmark GC & Promotion Attribution (Click Row to Jump)</h2>
      <div class="legend">Sorted by Total Promoted MB</div>
    </div>
    <div class="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Benchmark</th>
            <th>Thr</th>
            <th>Compile (s)</th>
            <th>Run (s)</th>
            <th>GCs Trig</th>
            <th>Promoted (Run)</th>
            <th>Promoted (Comp)</th>
            <th>STW Pause</th>
          </tr>
        </thead>
        <tbody id="benchTableBody"></tbody>
      </table>
    </div>
  </div>
</div>

<div class="tooltip" id="tooltip"></div>

<script>
const TRACE = __TRACE_JSON_PAYLOAD__;

// Color palette for benchmarks
const PALETTE = [
  "#38bdf8", "#a855f7", "#10b981", "#f43f5e", "#f59e0b",
  "#06b6d4", "#ec4899", "#84cc16", "#6366f1", "#14b8a6",
  "#eab308", "#f97316", "#8b5cf6", "#22c55e", "#e11d48"
];

function benchColor(name) {
  if (!name || name === "idle" || name === "main") return "#334155";
  let h = 0;
  for (let i = 0; i < name.length; i++) h = (h * 31 + name.charCodeAt(i)) >>> 0;
  return PALETTE[h % PALETTE.length];
}

function fmtMB(bytes) {
  return (bytes / (1024 * 1024)).toFixed(2) + " MB";
}

// State
let viewMinMs = 0.0;
let viewMaxMs = Math.max(1.0, TRACE.max_ts_ms);
let currentMs = TRACE.gc_events.length > 0 ? TRACE.gc_events[0].ts_start_ms : 0.0;
let selectedGcIdx = TRACE.gc_events.length > 0 ? 0 : -1;
let playing = false;
let hmMode = "active";

// Detect EXEC_PHASE_START marker if --precompile was used
const execMarker = (TRACE.markers || []).find(m => m.bench === "EXEC_PHASE_START");
if (execMarker) {
  const btnExec = document.getElementById("btnZoomExec");
  btnExec.style.display = "inline-block";
  btnExec.onclick = () => {
    viewMinMs = execMarker.ts_ms;
    viewMaxMs = TRACE.max_ts_ms;
    currentMs = Math.max(currentMs, viewMinMs);
    btnExec.classList.add("active");
    document.getElementById("btnZoomAll").classList.remove("active");
    renderAll();
  };
  document.getElementById("btnZoomAll").onclick = () => {
    viewMinMs = 0.0;
    viewMaxMs = TRACE.max_ts_ms;
    document.getElementById("btnZoomAll").classList.add("active");
    btnExec.classList.remove("active");
    renderAll();
  };
}

// Populate Top KPI Strip
function initKPIs() {
  const minorCnt = TRACE.gc_events.filter(g => g.type === "MINOR" || g.type === "LOCAL_MINOR").length;
  const majorCnt = TRACE.gc_events.filter(g => g.type !== "MINOR" && g.type !== "LOCAL_MINOR").length;
  const totalPauseMs = TRACE.gc_events.reduce((acc, g) => acc + g.pause_ms, 0);
  const totalPromotedBytes = TRACE.gc_events.reduce((acc, g) => acc + (g.bytes_promoted_total || 0), 0);
  const peakOldGen = TRACE.gc_events.reduce((acc, g) => Math.max(acc, g.old_gen_after || 0), 0);

  const kpis = [
    { lbl: "Worker Threads", val: `${TRACE.max_tid} Native` },
    { lbl: "Total Wall Time", val: `${(TRACE.max_ts_ms / 1000).toFixed(2)} s` },
    { lbl: "Minor / Major GCs", val: `${minorCnt} / ${majorCnt}` },
    { lbl: "Total STW Pause", val: `${(totalPauseMs / 1000).toFixed(3)} s (${((totalPauseMs / Math.max(1, TRACE.max_ts_ms))*100).toFixed(1)}%)` },
    { lbl: "Total Promoted", val: fmtMB(totalPromotedBytes) },
    { lbl: "Peak Immix Live", val: fmtMB(peakOldGen) }
  ];
  document.getElementById("kpiStrip").innerHTML = kpis.map(k =>
    `<div class="kpi-box"><div class="lbl">${k.lbl}</div><div class="val">${k.val}</div></div>`
  ).join("");
}

// Populate Benchmark Attribution Table
function initBenchTable() {
  const tbody = document.getElementById("benchTableBody");
  tbody.innerHTML = TRACE.bench_summary.map(b => {
    const col = benchColor(b.bench);
    return `<tr onclick="jumpToBenchmark('${b.bench}')">
      <td><span class="dot" style="background:${col}"></span><strong>${b.bench}</strong></td>
      <td>T${b.tid}</td>
      <td>${(b.compile_ms / 1000).toFixed(3)}s</td>
      <td>${(b.run_ms / 1000).toFixed(3)}s</td>
      <td><strong>${b.gcs_triggered}</strong> (${b.minor_triggered}m/${b.major_triggered}M)</td>
      <td style="color:#f97316;font-weight:700;">${fmtMB(b.promoted_bytes_run)}</td>
      <td style="color:#94a3b8;">${fmtMB(b.promoted_bytes_compile)}</td>
      <td>${b.stw_pause_ms.toFixed(1)} ms</td>
    </tr>`;
  }).join("");
}

window.jumpToBenchmark = function(benchName) {
  const runSl = TRACE.swimlanes.find(s => s.bench === benchName && s.phase === "run")
             || TRACE.swimlanes.find(s => s.bench === benchName);
  if (runSl) {
    setPlayheadMs(runSl.start_ms + runSl.duration_ms * 0.5);
  }
};

function findNearestGcIndex(ms) {
  if (TRACE.gc_events.length === 0) return -1;
  let bestIdx = 0;
  let bestDist = Infinity;
  for (let i = 0; i < TRACE.gc_events.length; i++) {
    const d = Math.abs(TRACE.gc_events[i].ts_start_ms - ms);
    if (d < bestDist) {
      bestDist = d;
      bestIdx = i;
    }
  }
  return bestIdx;
}

function setPlayheadMs(ms, snapGcIdx = null) {
  currentMs = Math.max(viewMinMs, Math.min(viewMaxMs, ms));
  if (snapGcIdx !== null) {
    selectedGcIdx = snapGcIdx;
  } else {
    selectedGcIdx = findNearestGcIndex(currentMs);
  }
  const slider = document.getElementById("timeSlider");
  slider.value = Math.round(((currentMs - viewMinMs) / Math.max(1e-6, viewMaxMs - viewMinMs)) * 1000);
  const gcTxt = selectedGcIdx >= 0
    ? ` | GC #${TRACE.gc_events[selectedGcIdx].cycle} (${TRACE.gc_events[selectedGcIdx].type})`
    : "";
  document.getElementById("timeReadout").textContent = `t = ${(currentMs / 1000).toFixed(3)} s${gcTxt}`;
  renderAll();
}

// Interpolate state of threads at `currentMs`
function getThreadStatesAt(ms) {
  // Check if `ms` is near the selected GC event (within 25ms or stepped to GC)
  const gc = selectedGcIdx >= 0 ? TRACE.gc_events[selectedGcIdx] : null;
  const nearGc = gc && Math.abs(gc.ts_start_ms - ms) <= Math.max(20.0, gc.pause_ms * 2 + 5.0);

  const states = [];
  for (let tid = 0; tid <= TRACE.max_tid; tid++) {
    if (nearGc) {
      const gt = (gc.threads || []).find(t => t.tid === tid);
      if (gt) {
        states.push({
          tid,
          bench: gt.bench || "idle",
          phase: gt.phase || "idle",
          used: gt.used_before || 0,
          cap: gt.cap_before || TRACE.init.nursery_size,
          cap_after: gt.cap_after || gt.cap_before || TRACE.init.nursery_size,
          promoted: gt.promoted || 0,
          isTrigger: gc.trigger_tid === tid,
          inGc: true,
          gcCycle: gc.cycle,
          gcType: gc.type
        });
        continue;
      }
    }
    // Otherwise find latest sample <= ms
    let bestSample = null;
    for (let i = 0; i < TRACE.samples.length; i++) {
      if (TRACE.samples[i].ts_ms <= ms) bestSample = TRACE.samples[i];
      else break;
    }
    const st = bestSample ? (bestSample.threads || []).find(t => t.tid === tid) : null;
    // Also check swimlane at ms
    const activeSl = TRACE.swimlanes.find(s => s.tid === tid && s.start_ms <= ms && ms <= s.end_ms);
    states.push({
      tid,
      bench: activeSl ? activeSl.bench : (st ? st.bench : (tid === 0 ? "main" : "idle")),
      phase: activeSl ? activeSl.phase : (st ? st.phase : (tid === 0 ? "coord" : "idle")),
      used: st ? st.used : 0,
      cap: st ? st.cap : TRACE.init.nursery_size,
      cap_after: st ? st.cap : TRACE.init.nursery_size,
      promoted: 0,
      isTrigger: false,
      inGc: false
    });
  }
  return states;
}

// Render Live Nursery Cards (Left Column of Panel 2)
function renderNurseryCards() {
  const states = getThreadStatesAt(currentMs);
  const container = document.getElementById("nurseryCards");
  container.innerHTML = states.map(st => {
    const cap = Math.max(1, st.cap);
    const usedPct = Math.min(100, (st.used / cap) * 100);
    const promPct = Math.min(100, (st.promoted / cap) * 100);
    const reclBytes = Math.max(0, st.used - st.promoted);
    const reclPct = Math.max(0, usedPct - promPct);
    const col = benchColor(st.bench);
    const resizedBadge = st.cap_after > st.cap
      ? `<span class="trig-tag" style="background:#8b5cf6">DOUBLED &rarr; ${fmtMB(st.cap_after)}</span>`
      : "";
    const trigBadge = st.isTrigger
      ? `<span class="trig-tag">TRIGGERED ${st.gcType} #${st.gcCycle}</span>`
      : "";

    const detailRight = st.inGc
      ? `<span style="color:#f97316;font-weight:700;">Promoted: ${fmtMB(st.promoted)}</span> / <span style="color:#38bdf8">${fmtMB(st.used)}</span> (${ fmtMB(st.cap) } cap)`
      : `<strong>${fmtMB(st.used)}</strong> / ${fmtMB(st.cap)} (${usedPct.toFixed(0)}%)`;

    return `<div class="nursery-row ${st.isTrigger ? 'triggered' : ''}">
      <div class="nursery-row-top">
        <div>
          <span class="tid-badge">T${st.tid}</span>
          <span class="bench-badge" style="background:${col}22;color:${col};border:1px solid ${col}66">${st.bench} (${st.phase})</span>
          ${trigBadge}${resizedBadge}
        </div>
        <div>${detailRight}</div>
      </div>
      <div class="progress-outer">
        ${st.inGc
          ? `<div class="progress-promoted" style="width:${promPct.toFixed(1)}%"></div>
             <div class="progress-reclaimed" style="left:${promPct.toFixed(1)}%;width:${reclPct.toFixed(1)}%"></div>`
          : `<div class="progress-fill" style="width:${usedPct.toFixed(1)}%"></div>`
        }
      </div>
    </div>`;
  }).join("");
}

// Render Panel 1: Swimlanes Canvas
function renderSwimlanes() {
  const canvas = document.getElementById("swimlaneCanvas");
  const dpr = window.devicePixelRatio || 1;
  const rect = canvas.getBoundingClientRect();
  canvas.width = rect.width * dpr;
  canvas.height = rect.height * dpr;
  const ctx = canvas.getContext("2d");
  ctx.scale(dpr, dpr);

  const W = rect.width;
  const H = rect.height;
  const padL = 54, padR = 16, padT = 18, padB = 22;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;
  const numLanes = TRACE.max_tid + 1;
  const laneH = plotH / Math.max(1, numLanes);

  ctx.clearRect(0, 0, W, H);

  const msToX = ms => padL + ((ms - viewMinMs) / Math.max(1e-6, viewMaxMs - viewMinMs)) * plotW;

  // Draw lane backgrounds & labels
  for (let tid = 0; tid <= TRACE.max_tid; tid++) {
    const y = padT + tid * laneH;
    ctx.fillStyle = tid % 2 === 0 ? "#0e1522" : "#121b2b";
    ctx.fillRect(padL, y, plotW, laneH - 2);
    ctx.fillStyle = "#94a3b8";
    ctx.font = "600 11px monospace";
    ctx.textAlign = "right";
    ctx.fillText(tid === 0 ? "T0 Main" : `T${tid} Work`, padL - 8, y + laneH * 0.65);
  }

  // Draw Swimlane blocks
  for (const sl of TRACE.swimlanes) {
    if (sl.end_ms < viewMinMs || sl.start_ms > viewMaxMs) continue;
    const x0 = Math.max(padL, msToX(sl.start_ms));
    const x1 = Math.min(padL + plotW, msToX(sl.end_ms));
    const bw = Math.max(1.5, x1 - x0);
    const y = padT + sl.tid * laneH + 2;
    const bh = laneH - 6;
    const col = benchColor(sl.bench);

    ctx.fillStyle = sl.phase === "run" ? col : col + "44";
    ctx.fillRect(x0, y, bw, bh);
    ctx.strokeStyle = col;
    ctx.lineWidth = 1;
    ctx.strokeRect(x0, y, bw, bh);

    if (bw > 34) {
      ctx.fillStyle = sl.phase === "run" ? "#0b0f17" : "#e2e8f0";
      ctx.font = "700 10px sans-serif";
      ctx.textAlign = "left";
      ctx.save();
      ctx.beginPath();
      ctx.rect(x0 + 2, y, bw - 4, bh);
      ctx.clip();
      ctx.fillText(`${sl.bench} (${sl.phase === 'run' ? 'run' : 'comp'})`, x0 + 4, y + bh * 0.72);
      ctx.restore();
    }
  }

  // Draw STW GC vertical bands across all lanes (or single-lane badge for LOCAL_MINOR)
  for (let i = 0; i < TRACE.gc_events.length; i++) {
    const g = TRACE.gc_events[i];
    if (g.ts_end_ms < viewMinMs || g.ts_start_ms > viewMaxMs) continue;
    const gx = msToX(g.ts_start_ms);
    const gw = Math.max(2.0, msToX(g.ts_end_ms) - gx);
    if (g.type === "LOCAL_MINOR") {
      const tid = g.trigger_tid || 0;
      const ly = padT + tid * laneH + 2;
      const lh = laneH - 6;
      ctx.fillStyle = "rgba(56, 189, 248, 0.72)";
      ctx.fillRect(gx, ly, gw, lh);
      if (i === selectedGcIdx) {
        ctx.strokeStyle = "#ffffff";
        ctx.lineWidth = 1.5;
        ctx.strokeRect(gx - 1, ly, gw + 2, lh);
      }
    } else {
      const isMajor = g.type !== "MINOR";
      ctx.fillStyle = isMajor ? "rgba(239, 68, 68, 0.38)" : "rgba(245, 158, 11, 0.24)";
      ctx.fillRect(gx, padT, gw, plotH);
      if (i === selectedGcIdx) {
        ctx.strokeStyle = "#ffffff";
        ctx.lineWidth = 1.5;
        ctx.strokeRect(gx - 1, padT, gw + 2, plotH);
      }
    }
  }

  // Draw EXEC_PHASE_START marker line if present
  if (execMarker && execMarker.ts_ms >= viewMinMs && execMarker.ts_ms <= viewMaxMs) {
    const mx = msToX(execMarker.ts_ms);
    ctx.strokeStyle = "#10b981";
    ctx.setLineDash([4, 4]);
    ctx.lineWidth = 2;
    ctx.beginPath();
    ctx.moveTo(mx, padT);
    ctx.lineTo(mx, padT + plotH);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.fillStyle = "#10b981";
    ctx.font = "700 10px sans-serif";
    ctx.textAlign = "left";
    ctx.fillText("▶ PURE PARALLEL BENCHMARK RUN", mx + 4, padT + 10);
  }

  // Playhead cursor line
  const px = msToX(currentMs);
  ctx.strokeStyle = "#38bdf8";
  ctx.lineWidth = 2;
  ctx.beginPath();
  ctx.moveTo(px, 4);
  ctx.lineTo(px, H - padB);
  ctx.stroke();

  // Time Axis Ticks
  ctx.fillStyle = "#8b9bb4";
  ctx.font = "10px monospace";
  ctx.textAlign = "center";
  for (let k = 0; k <= 8; k++) {
    const t = viewMinMs + (k / 8) * (viewMaxMs - viewMinMs);
    const tx = msToX(t);
    ctx.fillText(`${(t / 1000).toFixed(2)}s`, tx, H - 6);
  }
}

// Render Panel 2 Right: Synchronized Per-Thread Nursery Sawtooth Lanes
function renderSawtooth() {
  const canvas = document.getElementById("sawtoothCanvas");
  const dpr = window.devicePixelRatio || 1;
  const rect = canvas.getBoundingClientRect();
  canvas.width = rect.width * dpr;
  canvas.height = rect.height * dpr;
  const ctx = canvas.getContext("2d");
  ctx.scale(dpr, dpr);

  const W = rect.width;
  const H = rect.height;
  const padL = 44, padR = 14, padT = 10, padB = 22;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;

  const numThreads = Math.max(1, TRACE.max_tid); // T1..TN (or T0 if max_tid == 0)
  const startTid = TRACE.max_tid >= 1 ? 1 : 0;
  const countLanes = TRACE.max_tid >= 1 ? TRACE.max_tid : 1;
  const laneH = plotH / countLanes;

  ctx.clearRect(0, 0, W, H);
  const msToX = ms => padL + ((ms - viewMinMs) / Math.max(1e-6, viewMaxMs - viewMinMs)) * plotW;

  // Build unified chronological points per thread from samples + GC before/after points
  for (let idx = 0; idx < countLanes; idx++) {
    const tid = startTid + idx;
    const yTop = padT + idx * laneH;
    const yBot = yTop + laneH - 4;
    const hLane = yBot - yTop;

    ctx.fillStyle = idx % 2 === 0 ? "#0e1522" : "#121b2b";
    ctx.fillRect(padL, yTop, plotW, hLane);

    ctx.fillStyle = "#94a3b8";
    ctx.font = "600 10px monospace";
    ctx.textAlign = "right";
    ctx.fillText(`T${tid}`, padL - 6, yTop + hLane * 0.62);

    // Find max capacity for this thread
    let maxCap = TRACE.init.nursery_size || 16777216;
    for (const g of TRACE.gc_events) {
      const gt = (g.threads || []).find(t => t.tid === tid);
      if (gt && gt.cap_after > maxCap) maxCap = gt.cap_after;
    }

    // Collect sawtooth vertices (ts, used, cap)
    const pts = [];
    for (const s of TRACE.samples) {
      if (s.ts_ms < viewMinMs || s.ts_ms > viewMaxMs) continue;
      const st = (s.threads || []).find(t => t.tid === tid);
      if (st) pts.push({ ts: s.ts_ms, used: st.used, cap: st.cap });
    }
    for (const g of TRACE.gc_events) {
      if (g.ts_end_ms < viewMinMs || g.ts_start_ms > viewMaxMs) continue;
      const gt = (g.threads || []).find(t => t.tid === tid);
      if (gt) {
        pts.push({ ts: g.ts_start_ms - 0.01, used: gt.used_before, cap: gt.cap_before });
        pts.push({ ts: g.ts_end_ms + 0.01, used: 0, cap: gt.cap_after });
      }
    }
    pts.sort((a, b) => a.ts - b.ts);

    if (pts.length > 1) {
      ctx.beginPath();
      ctx.moveTo(msToX(pts[0].ts), yBot);
      for (const p of pts) {
        const px = msToX(p.ts);
        const py = yBot - Math.min(1.0, p.used / maxCap) * (hLane - 4);
        ctx.lineTo(px, py);
      }
      ctx.lineTo(msToX(pts[pts.length - 1].ts), yBot);
      ctx.closePath();
      ctx.fillStyle = "rgba(56, 189, 248, 0.22)";
      ctx.fill();

      ctx.beginPath();
      for (let i = 0; i < pts.length; i++) {
        const px = msToX(pts[i].ts);
        const py = yBot - Math.min(1.0, pts[i].used / maxCap) * (hLane - 4);
        if (i === 0) ctx.moveTo(px, py);
        else ctx.lineTo(px, py);
      }
      ctx.strokeStyle = "#38bdf8";
      ctx.lineWidth = 1.3;
      ctx.stroke();
    }

    // Draw Promoted Bytes spikes (orange bars) & Trigger dots (red) at each GC
    for (const g of TRACE.gc_events) {
      if (g.ts_end_ms < viewMinMs || g.ts_start_ms > viewMaxMs) continue;
      const gt = (g.threads || []).find(t => t.tid === tid);
      if (!gt) continue;
      const gx = msToX(g.ts_start_ms);
      const ph = Math.min(1.0, (gt.promoted || 0) / maxCap) * (hLane - 4);
      if (ph > 0.5) {
        ctx.fillStyle = "#f97316";
        ctx.fillRect(gx - 1.5, yBot - ph, 3.0, ph);
      }
      if (g.trigger_tid === tid) {
        ctx.fillStyle = "#ef4444";
        ctx.beginPath();
        ctx.arc(gx, yTop + 4, 2.8, 0, Math.PI * 2);
        ctx.fill();
      }
    }
  }

  // Playhead line
  const px = msToX(currentMs);
  ctx.strokeStyle = "#38bdf8";
  ctx.lineWidth = 1.5;
  ctx.beginPath();
  ctx.moveTo(px, padT);
  ctx.lineTo(px, H - padB);
  ctx.stroke();
}

// Render Panel 3: Old Gen Curve + 2D Spatial Immix Block Heatmap
function renderOldGenAndHeatmap() {
  const canvas = document.getElementById("oldGenCanvas");
  const dpr = window.devicePixelRatio || 1;
  const rect = canvas.getBoundingClientRect();
  canvas.width = rect.width * dpr;
  canvas.height = rect.height * dpr;
  const ctx = canvas.getContext("2d");
  ctx.scale(dpr, dpr);

  const W = rect.width;
  const H = rect.height;
  const padL = 56, padR = 14, padT = 12, padB = 22;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;
  const msToX = ms => padL + ((ms - viewMinMs) / Math.max(1e-6, viewMaxMs - viewMinMs)) * plotW;

  ctx.clearRect(0, 0, W, H);
  ctx.fillStyle = "#0e1522";
  ctx.fillRect(padL, padT, plotW, plotH);

  // Build Old Gen curve points
  const ogPts = [];
  let maxOg = 67108864;
  for (const s of TRACE.samples) {
    if (s.ts_ms < viewMinMs || s.ts_ms > viewMaxMs) continue;
    ogPts.push({ ts: s.ts_ms, used: s.old_gen_used, cap: s.old_gen_cap });
    if (s.old_gen_used > maxOg) maxOg = s.old_gen_used;
  }
  for (const g of TRACE.gc_events) {
    if (g.ts_end_ms < viewMinMs || g.ts_start_ms > viewMaxMs) continue;
    ogPts.push({ ts: g.ts_start_ms, used: g.old_gen_before, cap: g.old_gen_cap });
    ogPts.push({ ts: g.ts_end_ms, used: g.old_gen_after, cap: g.old_gen_cap });
    if (g.old_gen_after > maxOg) maxOg = g.old_gen_after;
    if (g.old_gen_before > maxOg) maxOg = g.old_gen_before;
  }
  ogPts.sort((a, b) => a.ts - b.ts);
  maxOg *= 1.15;

  if (ogPts.length > 1) {
    ctx.beginPath();
    ctx.moveTo(msToX(ogPts[0].ts), padT + plotH);
    for (const p of ogPts) {
      const x = msToX(p.ts);
      const y = padT + plotH - (p.used / maxOg) * plotH;
      ctx.lineTo(x, y);
    }
    ctx.lineTo(msToX(ogPts[ogPts.length - 1].ts), padT + plotH);
    ctx.closePath();
    ctx.fillStyle = "rgba(16, 185, 129, 0.22)";
    ctx.fill();

    ctx.beginPath();
    for (let i = 0; i < ogPts.length; i++) {
      const x = msToX(ogPts[i].ts);
      const y = padT + plotH - (ogPts[i].used / maxOg) * plotH;
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = "#10b981";
    ctx.lineWidth = 2;
    ctx.stroke();
  }

  // Y axis labels
  ctx.fillStyle = "#8b9bb4";
  ctx.font = "10px monospace";
  ctx.textAlign = "right";
  ctx.fillText(fmtMB(maxOg), padL - 6, padT + 10);
  ctx.fillText(fmtMB(maxOg * 0.5), padL - 6, padT + plotH * 0.5);
  ctx.fillText("0 MB", padL - 6, padT + plotH);

  // Playhead
  const px = msToX(currentMs);
  ctx.strokeStyle = "#38bdf8";
  ctx.lineWidth = 1.5;
  ctx.beginPath();
  ctx.moveTo(px, padT);
  ctx.lineTo(px, padT + plotH);
  ctx.stroke();

  // Render 64-Cell Spatial Immix Block Heatmap for selectedGcIdx
  const gc = selectedGcIdx >= 0 ? TRACE.gc_events[selectedGcIdx] : null;
  const grid = document.getElementById("heatmapGrid");
  const statsBar = document.getElementById("immixStatsBar");

  if (!gc) {
    grid.innerHTML = "<div style='grid-column:span 16;color:var(--muted);'>No GC cycles recorded in trace.</div>";
    return;
  }

  const ib = gc.immix_blocks || { free: 0, recyclable: 0, full: 0, highest_used: 0, total: 1 };
  statsBar.innerHTML = `
    <span><strong>GC #${gc.cycle} (${gc.type})</strong> | Pause: <strong>${gc.pause_ms.toFixed(2)} ms</strong></span>
    <span>Blocks &mdash; Full: <strong style="color:#10b981">${ib.full}</strong> | Recyclable: <strong style="color:#06b6d4">${ib.recyclable}</strong> | Free: <strong>${ib.free}</strong></span>
    <span>Dirty Cards Scanned: <strong>${gc.dirty_cards}</strong> | Live Heap: <strong>${fmtMB(gc.old_gen_after)}</strong></span>
  `;

  const hm = hmMode === "active" ? (gc.heatmap_active || []) : (gc.heatmap_full || []);
  grid.innerHTML = hm.map((pct, idx) => {
    let bg = "#1e293b";
    if (pct >= 95) bg = "#10b981";
    else if (pct >= 60) bg = "#0d9488";
    else if (pct >= 25) bg = "#0284c7";
    else if (pct > 0) bg = "#3b82f6";
    return `<div class="hm-cell" style="background:${bg}" title="Spatial Bucket ${idx+1}/64: ${pct}% Line Occupancy">${pct}%</div>`;
  }).join("");
}

function renderAll() {
  renderSwimlanes();
  renderNurseryCards();
  renderSawtooth();
  renderOldGenAndHeatmap();
}

// Interactive Scrubber & Canvas Click Handlers
document.getElementById("timeSlider").addEventListener("input", e => {
  const frac = parseFloat(e.target.value) / 1000.0;
  setPlayheadMs(viewMinMs + frac * (viewMaxMs - viewMinMs));
});

function attachCanvasClick(canvasId, padLeft) {
  const c = document.getElementById(canvasId);
  c.addEventListener("mousedown", e => {
    const r = c.getBoundingClientRect();
    const x = e.clientX - r.left;
    const plotW = r.width - padLeft - 16;
    if (x >= padLeft && x <= padLeft + plotW) {
      const frac = (x - padLeft) / plotW;
      setPlayheadMs(viewMinMs + frac * (viewMaxMs - viewMinMs));
    }
  });
}
attachCanvasClick("swimlaneCanvas", 54);
attachCanvasClick("sawtoothCanvas", 44);
attachCanvasClick("oldGenCanvas", 56);

document.getElementById("btnPrevGc").onclick = () => {
  if (TRACE.gc_events.length === 0) return;
  const idx = Math.max(0, selectedGcIdx - 1);
  setPlayheadMs(TRACE.gc_events[idx].ts_start_ms, idx);
};
document.getElementById("btnNextGc").onclick = () => {
  if (TRACE.gc_events.length === 0) return;
  const idx = Math.min(TRACE.gc_events.length - 1, selectedGcIdx + 1);
  setPlayheadMs(TRACE.gc_events[idx].ts_start_ms, idx);
};

document.getElementById("btnHmActive").onclick = () => {
  hmMode = "active";
  document.getElementById("btnHmActive").classList.add("active");
  document.getElementById("btnHmFull").classList.remove("active");
  renderOldGenAndHeatmap();
};
document.getElementById("btnHmFull").onclick = () => {
  hmMode = "full";
  document.getElementById("btnHmFull").classList.add("active");
  document.getElementById("btnHmActive").classList.remove("active");
  renderOldGenAndHeatmap();
};

const btnPlay = document.getElementById("btnPlay");
btnPlay.onclick = () => {
  playing = !playing;
  btnPlay.textContent = playing ? "⏸ Pause" : "▶ Play";
  if (playing) requestAnimationFrame(playStep);
};

function playStep() {
  if (!playing) return;
  const step = (viewMaxMs - viewMinMs) / 400.0;
  let nextMs = currentMs + step;
  if (nextMs > viewMaxMs) nextMs = viewMinMs;
  setPlayheadMs(nextMs);
  requestAnimationFrame(playStep);
}

window.addEventListener("resize", renderAll);
initKPIs();
initBenchTable();
setPlayheadMs(currentMs, selectedGcIdx);
</script>
</body>
</html>
"""


def generate_html(data, out_path):
    payload_json = json.dumps(data)
    html_content = HTML_TEMPLATE.replace("__TRACE_JSON_PAYLOAD__", payload_json)
    with open(out_path, "w", encoding="utf-8") as f:
        f.write(html_content)


def print_console_summary(data, html_path, perfetto_path):
    minor_cnt = sum(1 for g in data["gc_events"] if g["type"] in ("MINOR", "LOCAL_MINOR"))
    major_cnt = sum(1 for g in data["gc_events"] if g["type"] not in ("MINOR", "LOCAL_MINOR"))
    total_pause = sum(g.get("pause_ms", 0.0) for g in data["gc_events"])
    total_promoted = sum(g.get("bytes_promoted_total", 0) for g in data["gc_events"])
    peak_og = max((g.get("old_gen_after", 0) for g in data["gc_events"]), default=0)

    print("========================================================================================")
    print("        SCHEME16 MULTITHREADED GC & NURSERY TELEMETRY VISUALIZATION SUMMARY             ")
    print("========================================================================================")
    print(f"  Active Worker Threads     : {data['max_tid']} native threads (+ T0 Main Coordinator)")
    print(f"  Total Trace Duration      : {data['max_ts_ms']/1000.0:.3f} s")
    print(f"  GC Collections Recorded   : {len(data['gc_events'])} total ({minor_cnt} Minor, {major_cnt} Major Immix)")
    print(f"  Total STW Pause Time      : {total_pause/1000.0:.3f} s ({total_pause/max(1.0, data['max_ts_ms'])*100.0:.2f}% of wall time)")
    print(f"  Total Nursery Promoted    : {total_promoted/(1024*1024):.2f} MB")
    print(f"  Peak Immix Old-Gen Live   : {peak_og/(1024*1024):.2f} MB")
    print("----------------------------------------------------------------------------------------")
    print("  Top 8 Benchmarks by Nursery->Immix Promotion & GC Triggers:")
    for b in data["bench_summary"][:8]:
        tot_p = (b["promoted_bytes_run"] + b["promoted_bytes_compile"]) / (1024 * 1024)
        run_p = b["promoted_bytes_run"] / (1024 * 1024)
        print(f"    - {b['bench']:<12} (T{b['tid']}) | GCs Triggered: {b['gcs_triggered']:>3} | Promoted: {tot_p:>7.2f} MB (Run: {run_p:>6.2f} MB)")
    print("----------------------------------------------------------------------------------------")
    print(f"  Interactive HTML5 Dashboard : {html_path}")
    if perfetto_path:
        print(f"  Perfetto / Chrome Trace     : {perfetto_path}")
    print("========================================================================================")


def main():
    parser = argparse.ArgumentParser(description="Scheme16 Multithreaded GC & Nursery Visualizer")
    parser.add_argument("--trace", required=True, help="Input JSONL trace file from SCHEME16_GC_TRACE")
    parser.add_argument("--html", default="build/gc-visualization.html", help="Output interactive HTML5 file")
    parser.add_argument("--perfetto", default="build/gc-perfetto.json", help="Output Perfetto/Chrome trace JSON")
    args = parser.parse_args()

    if not os.path.exists(args.trace):
        print(f"Error: trace file '{args.trace}' not found.", file=sys.stderr)
        sys.exit(1)

    data = load_trace(args.trace)
    os.makedirs(os.path.dirname(os.path.abspath(args.html)), exist_ok=True)
    generate_html(data, args.html)
    if args.perfetto:
        export_perfetto(data, args.perfetto)
    print_console_summary(data, args.html, args.perfetto)


if __name__ == "__main__":
    main()

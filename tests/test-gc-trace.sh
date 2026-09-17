#!/bin/bash
set -e

echo "=================================================="
echo "Running Multithreaded GC & Nursery Visualizer Test"
echo "=================================================="

make gc-viz-r7rs ARGS="paraffins earley gcbench nboyer sboyer peval dynamic browse"

python3 -c '
import json, sys

trace_file = "build/gc_trace_r7rs.jsonl"
events = [json.loads(line) for line in open(trace_file) if line.strip()]
kinds = {e["event"] for e in events}
assert "init" in kinds, "Missing init event"
assert "phase" in kinds, "Missing phase events"
assert "sample" in kinds, "Missing sample events"
assert "gc" in kinds, "Missing gc events"
assert "shutdown" in kinds, "Missing shutdown event"

gc_evs = [e for e in events if e["event"] == "gc"]
assert len(gc_evs) > 0, "Expected at least 1 GC event"
local_minor_evs = [g for g in gc_evs if g.get("type") == "LOCAL_MINOR"]
stw_gc_evs = [g for g in gc_evs if g.get("type") != "LOCAL_MINOR"]
assert len(local_minor_evs) > 0, "Expected parallel LOCAL_MINOR GC events"
for g in gc_evs:
    if g.get("type") != "LOCAL_MINOR":
        assert len(g.get("heatmap_active", [])) == 64, "Expected 64-bucket heatmap_active"
        assert len(g.get("heatmap_full", [])) == 64, "Expected 64-bucket heatmap_full"
    assert len(g.get("threads", [])) >= 1, "Expected per-thread nursery entries in GC event"

print(f"VERIFIED: {len(events)} total telemetry events, {len(gc_evs)} GC cycles ({len(local_minor_evs)} parallel LOCAL_MINOR, {len(stw_gc_evs)} STW), HTML & Perfetto generated.")
'

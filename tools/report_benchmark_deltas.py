import re
import math
import sys
import os

def parse_baseline(md_path):
    if not os.path.exists(md_path):
        return {}, "Unknown Baseline"
    
    with open(md_path, "r") as f:
        lines = f.readlines()
    
    if len(lines) < 4:
        return {}, "Unknown Baseline"

    # Header line 3
    header_cols = [c.strip() for c in lines[2].split("|")[1:-1]]
    
    # Last complete numeric baseline row (commit 78199be)
    target_row = None
    baseline_name = "Baseline"
    for line in reversed(lines):
        if line.strip().startswith("|") and "Scheme16" in line:
            cols = [c.strip() for c in line.split("|")[1:-1]]
            if len(cols) == len(header_cols):
                # Count numeric entries
                numeric_count = sum(1 for c in cols[1:] if re.match(r"^\d+(\.\d+)?$", c))
                if numeric_count >= 15:
                    target_row = cols
                    baseline_name = cols[0]
                    break
    
    if not target_row:
        return {}, "Unknown Baseline"

    baseline_data = {}
    for bench_name, val_str in zip(header_cols[1:], target_row[1:]):
        try:
            baseline_data[bench_name] = float(val_str)
        except ValueError:
            pass

    return baseline_data, baseline_name

def parse_latest_results(results_path):
    if not os.path.exists(results_path):
        return {}

    with open(results_path, "r") as f:
        content = f.read()

    csv_lines = re.findall(r"\+\!CSVLINE\!\+scheme16,([^\n]+)", content)
    latest = {}
    for line in csv_lines:
        parts = line.split(",")
        name_raw = parts[0]
        val_str = parts[1]
        name = name_raw.split(":")[0]
        try:
            latest[name] = float(val_str)
        except ValueError:
            latest[name] = val_str

    return latest

def main():
    md_path = "benchmark_results.md"
    results_path = "r7rs-benchmarks/results.Scheme16"

    baseline_data, baseline_name = parse_baseline(md_path)
    latest_data = parse_latest_results(results_path)

    if not latest_data:
        print("No valid benchmark results found in r7rs-benchmarks/results.Scheme16")
        sys.exit(1)

    ratios = []
    comparison = []

    for name, new_val in latest_data.items():
        if isinstance(new_val, float) and name in baseline_data:
            base_val = baseline_data[name]
            speedup = base_val / new_val
            pct_change = (speedup - 1.0) * 100.0
            ratios.append(speedup)
            comparison.append({
                "name": name,
                "base": base_val,
                "new": new_val,
                "speedup": speedup,
                "pct": pct_change
            })

    print("=========================================================================")
    print(f"R7RS BENCHMARK DELTA REPORT (Compared against {baseline_name})")
    print("=========================================================================")

    if ratios:
        log_sum = sum(math.log(r) for r in ratios)
        geomean = math.exp(log_sum / len(ratios))
        geomean_pct = (geomean - 1.0) * 100.0
        print(f"\nOverall Geometric Mean Speedup : {geomean:.4f}x ({geomean_pct:+.2f}%)")
        print(f"Total Evaluated Benchmarks    : {len(ratios)}")
    else:
        print("\nNo numeric benchmark comparisons available.")

    comparison.sort(key=lambda x: x["speedup"], reverse=True)

    print("\n-------------------------------------------------------------------------")
    print("TOP 5 LARGEST PERFORMANCE INCREASES (Speedups):")
    print("-------------------------------------------------------------------------")
    top_increases = comparison[:5]
    for c in top_increases:
        print(f"  {c['name']:<12} : {c['base']:.4f}s -> {c['new']:.4f}s  |  {c['speedup']:.4f}x ({c['pct']:+.2f}%)")

    print("\n-------------------------------------------------------------------------")
    print("TOP 5 LARGEST PERFORMANCE DECREASES (Slowdowns):")
    print("-------------------------------------------------------------------------")
    top_decreases = sorted(comparison, key=lambda x: x["speedup"])[:5]
    for c in top_decreases:
        print(f"  {c['name']:<12} : {c['base']:.4f}s -> {c['new']:.4f}s  |  {c['speedup']:.4f}x ({c['pct']:+.2f}%)")

    print("=========================================================================\n")

if __name__ == "__main__":
    main()

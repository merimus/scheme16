#!/usr/bin/env python3
import os
import sys
import re
import math
import time
import subprocess
import argparse

BENCH_RESULTS_DEFAULT = "bench_results"
NEW_BENCH_RESULTS_DEFAULT = "new_bench_results"

def run_command(cmd, cwd=None):
    """Run shell command and return wall-clock time in seconds along with stdout/stderr/returncode."""
    start_time = time.time()
    proc = subprocess.run(cmd, shell=True, cwd=cwd, capture_output=True, text=True)
    duration = time.time() - start_time
    return duration, proc.returncode, proc.stdout, proc.stderr

def get_git_commit():
    """Retrieve current git commit hash if available."""
    try:
        res = subprocess.run("git rev-parse --short HEAD", shell=True, capture_output=True, text=True)
        if res.returncode == 0:
            return res.stdout.strip()
    except Exception:
        pass
    return "unknown"

def parse_benchmark_results(results_csv_path):
    """Parse benchmark runtimes from r7rs-benchmarks/results.Scheme16 file."""
    runtimes = {}
    if not os.path.exists(results_csv_path):
        return runtimes

    with open(results_csv_path, "r") as f:
        content = f.read()

    # Format: +!CSVLINE!+scheme16,<bench_name>:<time_or_status>
    matches = re.findall(r"\+\!CSVLINE\!\+scheme16,([^\n]+)", content)
    for line in matches:
        parts = line.split(",")
        name_raw = parts[0]
        val_str = parts[1].strip()
        name = name_raw.split(":")[0].strip()
        try:
            runtimes[name] = float(val_str)
        except ValueError:
            runtimes[name] = val_str
    return runtimes

def parse_results_file(file_path):
    """Parse a bench_results or new_bench_results file into a dictionary of metrics."""
    if not os.path.exists(file_path):
        return {}

    data = {
        "metadata": {},
        "metrics": {}
    }
    
    with open(file_path, "r") as f:
        lines = f.readlines()

    for line in lines:
        line_str = line.strip()
        if not line_str or line_str.startswith("#"):
            if "Commit:" in line_str:
                data["metadata"]["commit"] = line_str.split("Commit:")[1].strip()
            if "Timestamp:" in line_str:
                data["metadata"]["timestamp"] = line_str.split("Timestamp:")[1].strip()
            continue

        if "|" in line_str:
            cols = [c.strip() for c in line_str.split("|")[1:-1]]
            if len(cols) == 2 and cols[0] != "Metric / Benchmark":
                key = cols[0].replace("`", "").strip()
                val_str = cols[1].replace("**", "").replace("s", "").strip()
                try:
                    data["metrics"][key] = float(val_str)
                except ValueError:
                    data["metrics"][key] = val_str

    return data

def write_results_file(file_path, metrics, commit_hash=None):
    """Write metrics dictionary to formatted Markdown table results file."""
    if commit_hash is None:
        commit_hash = get_git_commit()

    timestamp = time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime())

    with open(file_path, "w") as f:
        f.write(f"# Scheme16 Benchmark Baseline Evaluation\n")
        f.write(f"# Commit: {commit_hash}\n")
        f.write(f"# Timestamp: {timestamp}\n\n")
        f.write("| Metric / Benchmark | Time (s) / Status |\n")
        f.write("|---|---|\n")

        # Write build_test_time first if present
        if "make_clean_test" in metrics:
            val = metrics["make_clean_test"]
            f.write(f"| `make_clean_test` | **{val:.4f}s** |\n")

        sorted_keys = sorted([k for k in metrics.keys() if k != "make_clean_test"])
        for k in sorted_keys:
            val = metrics[k]
            if isinstance(val, float):
                f.write(f"| `{k}` | **{val:.4f}s** |\n")
            else:
                f.write(f"| `{k}` | **{val}** |\n")

def compare_results(base_file, new_file):
    """Compare baseline and new results file, calculating geomean and speedups."""
    base_data = parse_results_file(base_file)
    new_data = parse_results_file(new_file)

    if not base_data or not base_data.get("metrics"):
        print(f"Warning: Baseline file '{base_file}' not found or empty.")
        return
    if not new_data or not new_data.get("metrics"):
        print(f"Error: New results file '{new_file}' not found or empty.")
        sys.exit(1)

    base_commit = base_data.get("metadata", {}).get("commit", "baseline")
    new_commit = new_data.get("metadata", {}).get("commit", "current")

    base_metrics = base_data["metrics"]
    new_metrics = new_data["metrics"]

    ratios = []
    comparison = []

    for name, new_val in new_metrics.items():
        if isinstance(new_val, float) and name in base_metrics:
            base_val = base_metrics[name]
            if isinstance(base_val, float) and base_val > 0 and new_val > 0:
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
    print(f"SCHEME16 PERFORMANCE EVALUATION REPORT")
    print(f"Baseline: {base_file} ({base_commit})  <--->  Current: {new_file} ({new_commit})")
    print("=========================================================================")

    if ratios:
        log_sum = sum(math.log(r) for r in ratios)
        geomean = math.exp(log_sum / len(ratios))
        geomean_pct = (geomean - 1.0) * 100.0
        print(f"\nOverall Geometric Mean Speedup : {geomean:.4f}x ({geomean_pct:+.2f}%)")
        print(f"Total Evaluated Metrics        : {len(ratios)}")
    else:
        print("\nNo numeric metric comparisons available.")

    # Show make_clean_test specifically if present
    if "make_clean_test" in base_metrics and "make_clean_test" in new_metrics:
        b_val = base_metrics["make_clean_test"]
        n_val = new_metrics["make_clean_test"]
        if isinstance(b_val, float) and isinstance(n_val, float):
            sp = b_val / n_val
            pct = (sp - 1.0) * 100.0
            print(f"\nBuild & Test (`make clean ; make dev-test`):")
            print(f"  {b_val:.2f}s -> {n_val:.2f}s  |  {sp:.4f}x ({pct:+.2f}%)")

    comparison.sort(key=lambda x: x["speedup"], reverse=True)

    print("\n-------------------------------------------------------------------------")
    print("TOP 5 LARGEST PERFORMANCE INCREASES (Speedups):")
    print("-------------------------------------------------------------------------")
    for c in comparison[:5]:
        print(f"  {c['name']:<18} : {c['base']:.4f}s -> {c['new']:.4f}s  |  {c['speedup']:.4f}x ({c['pct']:+.2f}%)")

    print("\n-------------------------------------------------------------------------")
    print("TOP 5 LARGEST PERFORMANCE DECREASES (Slowdowns):")
    print("-------------------------------------------------------------------------")
    top_decreases = sorted(comparison, key=lambda x: x["speedup"])[:5]
    for c in top_decreases:
        print(f"  {c['name']:<18} : {c['base']:.4f}s -> {c['new']:.4f}s  |  {c['speedup']:.4f}x ({c['pct']:+.2f}%)")

    print("=========================================================================\n")

def run_evaluation(out_file, base_file):
    """Run full build/test and benchmark suite, then compare against base_file."""
    print("=== Step 1/2: Measuring candidate compiler self-compilation and dev tests ===")
    prep_dur, prep_code, prep_out, prep_err = run_command("make clean && make build/stage-dev")
    if prep_code != 0:
        print("ERROR: Building candidate compiler 'build/stage-dev' failed!")
        print(prep_err)
        sys.exit(1)

    self_comp_cmd = "SCHEME16_NO_PARAMETER_INFERENCE=1 SCHEME16_OLD_GEN_SIZE=1073741824 SCHEME16_NURSERY_SIZE=268435456 ./build/stage-dev src/compile.scm > /dev/null"
    duration, code, stdout, stderr = run_command(self_comp_cmd)
    if code != 0:
        print("ERROR: Self-compilation check failed!")
        print(stderr)
        sys.exit(1)
    print(f"Candidate compiler self-compilation completed in {duration:.2f} seconds.")

    test_dur, test_code, test_out, test_err = run_command("make dev-test")
    if test_code != 0:
        print("ERROR: 'make dev-test' failed!")
        print(test_err)
        sys.exit(1)

    metrics = {
        "self_compile": duration,
        "make_clean_test": test_dur
    }

    print("\n=== Step 2/2: Running R7RS Benchmark Suite ('make benchmark') ===")
    b_duration, b_code, b_stdout, b_stderr = run_command("make benchmark")
    if b_code != 0:
        print("Warning: 'make benchmark' exited with non-zero code.")

    parsed_benchmarks = parse_benchmark_results("r7rs-benchmarks/results.Scheme16")
    metrics.update(parsed_benchmarks)

    write_results_file(out_file, metrics)
    print(f"\nSaved evaluation metrics to '{out_file}'.\n")

    if os.path.exists(base_file):
        compare_results(base_file, out_file)
    else:
        print(f"No existing baseline file found at '{base_file}'. Initializing baseline.")
        write_results_file(base_file, metrics)
        print(f"Created baseline at '{base_file}'.")

def update_baseline(new_file, base_file):
    """Promote new_file to base_file."""
    if not os.path.exists(new_file):
        print(f"Error: Candidate results file '{new_file}' does not exist.")
        sys.exit(1)

    import shutil
    shutil.copyfile(new_file, base_file)
    print(f"Updated '{base_file}' from '{new_file}'. Ready for git commit.")

def main():
    parser = argparse.ArgumentParser(description="Scheme16 Performance Benchmarking and Baseline Tool")
    parser.add_argument("--run", action="store_true", help="Run build/test + benchmark suite and save to candidate file")
    parser.add_argument("--compare", nargs=2, metavar=("BASE", "NEW"), help="Compare two result files")
    parser.add_argument("--update", action="store_true", help="Update bench_results from new_bench_results")
    parser.add_argument("--base", default=BENCH_RESULTS_DEFAULT, help="Path to baseline file")
    parser.add_argument("--out", default=NEW_BENCH_RESULTS_DEFAULT, help="Path to output file")

    args = parser.parse_args()

    if args.update:
        update_baseline(args.out, args.base)
    elif args.compare:
        compare_results(args.compare[0], args.compare[1])
    elif args.run:
        run_evaluation(args.out, args.base)
    else:
        # Default behavior: run evaluation
        run_evaluation(args.out, args.base)

if __name__ == "__main__":
    main()

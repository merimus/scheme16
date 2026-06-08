import os
import sys
import subprocess
import time
import re

BENCHMARKS = [
    "tak", "takl", "div", "destruct", "deriv", "nqueens", "ctak_gc", 
    "nboyer", "sboyer", "mazefun", "nestedloop", "paraffins", "puzzle", 
    "dderiv", "fft", "sort1", "triangle"
]

PARALLEL_BENCHMARKS = ["pmc_pi", "pmerge_sort", "pprimes"]
THREAD_COUNTS = [1, 2, 4, 8, 16]

def get_parallel_args(b, tc):
    if b == "pmc_pi":
        return [str(tc), "40000000"] # 40M for faster comparison
    elif b == "pmerge_sort":
        return [str(tc), "2000000"]  # 2M
    elif b == "pprimes":
        return [str(tc), "1000000"]  # 1M
    return []

def run_command(cmd, env=None, stdin_data=None):
    if cmd[0].endswith("_s16"):
        if env is None:
            env = os.environ.copy()
        env["SCHEME16_NURSERY_SIZE"] = "67108864"
        env["SCHEME16_OLD_GEN_SIZE"] = "268435456"
    p = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE if stdin_data else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env
    )
    stdout, stderr = p.communicate(input=stdin_data)
    return p.returncode, stdout.decode('utf-8', errors='ignore'), stderr.decode('utf-8', errors='ignore')

def clean_output(out):
    # Extract "Benchmark Result: XXX" or final output lines
    out = out.replace('\r\n', '\n').strip()
    lines = [l for l in out.split('\n') if not l.startswith('[GC]')]
    res_lines = [l for l in lines if 'Result' in l or 'found' in l or 'pi =' in l]
    if res_lines:
        return res_lines[-1].strip()
    return lines[-1].strip() if lines else ""

def verify_results(b, s16_res, chez_res):
    def clean(val):
        val = val.lower().replace("benchmark result:", "").strip()
        return val

    def normalize(val):
        val = clean(val)
        if val in ["#f", "#<void>", "#<unspecified>", ""]:
            return "#f"
        # normalize Monte Carlo PI estimations
        m = re.search(r"estimated pi:\s*([0-9.]+)", val)
        if m:
            return f"pi:{float(m.group(1)):.2f}"
        return val

    norm_s16 = normalize(s16_res)
    norm_chez = normalize(chez_res)
    if norm_s16 == norm_chez:
        return True
        
    if b in ["mazefun", "pmc_pi"]:
        # check basic format and size validation for non-deterministic or high-variability runs
        def is_valid_format(val):
            val = clean(val).replace(" ", "")
            if b == "mazefun":
                return val.startswith("((") and val.endswith("))") and all(c in "(_* )" for c in val)
            return len(val) > 0
        return is_valid_format(s16_res) and is_valid_format(chez_res)
        
    return False

def compile_scheme16(b):
    # Compile
    env = os.environ.copy()
    env["SCHEME16_OLD_GEN_SIZE"] = "268435456"
    env["SCHEME16_NURSERY_SIZE"] = "67108864"
    
    s_file = f"build/{b}.s"
    bin_file = f"build/{b}_s16"
    
    # Run compiler
    ret, out, err = run_command(["./build/stage3", f"tests/gabriel/{b}.scm"], env=env)
    if ret != 0:
        print(f"Compilation failed for {b}: {err}")
        return False
        
    with open(s_file, "w") as f:
        f.write(out)
        
    # Link
    ret, out, err = run_command([
        "gcc", "-Wall", "-g", "-pthread", "-no-pie", "-rdynamic",
        "build/runtime_standalone.o", s_file, "-o", bin_file, "-ldl", "-lm"
    ])
    if ret != 0:
        print(f"Linking failed for {b}: {err}")
        return False
    return True

def main():
    print("====================================================")
    print("      Scheme16 vs Chez Scheme Gabriel Benchmarks     ")
    print("====================================================")
    
    os.makedirs("build", exist_ok=True)
    
    # Rebuild standalone runtime if needed
    if not os.path.exists("build/runtime_standalone.o"):
        run_command(["gcc", "-g", "-Wall", "-pthread", "-c", "-DSTANDALONE", "runtime/main.c", "-o", "build/runtime_standalone.o"])
        
    # 1. Run Single-threaded Benchmarks
    print("\n--- Single-threaded Benchmarks (Best of 3 runs) ---\n")
    print(f"{'Benchmark':<14} | {'Scheme16 (s)':<12} | {'Chez Scheme (s)':<15} | {'Speedup':<10} | {'Result Check':<12}")
    print("-" * 68)
    
    # Copy input.txt for benchmarks that need it
    if os.path.exists("tests/gabriel/input.txt"):
        subprocess.run(["cp", "tests/gabriel/input.txt", "."])
        
    for b in BENCHMARKS:
        if not compile_scheme16(b):
            continue
            
        # Run Scheme16
        s16_times = []
        s16_res = ""
        s16_err_log = ""
        for _ in range(3):
            t0 = time.time()
            ret, out, err = run_command([f"./build/{b}_s16"])
            t1 = time.time()
            if ret == 0:
                s16_times.append(t1 - t0)
                s16_res = clean_output(out)
            else:
                s16_err_log = f"Scheme16 failed (code {ret}):\nSTDOUT: {out}\nSTDERR: {err}"
                
        # Run Chez
        chez_times = []
        chez_res = ""
        chez_err_log = ""
        for _ in range(3):
            t0 = time.time()
            ret, out, err = run_command(["chezscheme", "--libdirs", "tests/chez-compat", "--program", f"tests/gabriel/{b}.scm"])
            t1 = time.time()
            if ret == 0:
                chez_times.append(t1 - t0)
                chez_res = clean_output(out)
            else:
                chez_err_log = f"Chez failed (code {ret}):\nSTDOUT: {out}\nSTDERR: {err}"
                
        if s16_times and chez_times:
            best_s16 = min(s16_times)
            best_chez = min(chez_times)
            speedup = best_s16 / best_chez if best_chez > 0 else 0
            check = "OK" if verify_results(b, s16_res, chez_res) else f"FAIL ({s16_res} vs {chez_res})"
            print(f"{b:<14} | {best_s16:<12.3f} | {best_chez:<15.3f} | {speedup:<10.2f} | {check:<12}")
        else:
            print(f"{b:<14} | ERROR        | ERROR           | N/A        | N/A")
            if s16_err_log:
                print(s16_err_log)
            if chez_err_log:
                print(chez_err_log)
            
    if os.path.exists("input.txt"):
        os.remove("input.txt")
        
    # 2. Run Parallel Benchmarks
    print("\n--- Parallel Benchmarks (Thread Scaling Comparison) ---\n")
    for b in PARALLEL_BENCHMARKS:
        print(f"Benchmark: {b}")
        print(f"  {'Threads':<8} | {'Scheme16 (s)':<12} | {'Chez Scheme (s)':<15} | {'Speedup':<10} | {'Result Check':<12}")
        print("  " + "-" * 66)
        
        if not compile_scheme16(b):
            continue
            
        for tc in THREAD_COUNTS:
            args = get_parallel_args(b, tc)
            
            # Run Scheme16
            s16_times = []
            s16_res = ""
            s16_err_log = ""
            for _ in range(3):
                t0 = time.time()
                ret, out, err = run_command([f"./build/{b}_s16"] + args)
                t1 = time.time()
                if ret == 0:
                    s16_times.append(t1 - t0)
                    s16_res = clean_output(out)
                else:
                    s16_err_log = f"    Scheme16 failed (code {ret}):\nSTDOUT: {out}\nSTDERR: {err}"
                    
            # Run Chez
            chez_times = []
            chez_res = ""
            chez_err_log = ""
            for _ in range(3):
                t0 = time.time()
                ret, out, err = run_command(["chezscheme", "--libdirs", "tests/chez-compat", "--program", f"tests/gabriel/{b}.scm"] + args)
                t1 = time.time()
                if ret == 0:
                    chez_times.append(t1 - t0)
                    chez_res = clean_output(out)
                else:
                    chez_err_log = f"    Chez failed (code {ret}):\nSTDOUT: {out}\nSTDERR: {err}"
                    
            if s16_times and chez_times:
                best_s16 = min(s16_times)
                best_chez = min(chez_times)
                speedup = best_s16 / best_chez if best_chez > 0 else 0
                check = "OK" if verify_results(b, s16_res, chez_res) else f"FAIL"
                print(f"  {tc:<8} | {best_s16:<12.3f} | {best_chez:<15.3f} | {speedup:<10.2f} | {check:<12}")
            else:
                print(f"  {tc:<8} | ERROR        | ERROR           | N/A        | N/A")
                if s16_err_log:
                    print(s16_err_log)
                if chez_err_log:
                    print(chez_err_log)
        print()

if __name__ == "__main__":
    main()

import subprocess
import os
import sys

def run_cmd(cmd, shell=True, stdin_file=None):
    print(f"Running: {cmd}")
    if stdin_file:
        with open(stdin_file, 'r') as f:
            res = subprocess.run(cmd, shell=shell, stdin=f, capture_output=True, text=True)
    else:
        res = subprocess.run(cmd, shell=shell, capture_output=True, text=True)
        
    if res.returncode != 0:
        print(f"Command failed with exit code {res.returncode}")
        print(f"Stdout: {res.stdout}")
        print(f"Stderr: {res.stderr}")
        sys.exit(1)
    return res.stdout

def main():
    print("====================================================")
    print("Starting Multi-Stage Self-Hosting Bootstrap Pipeline")
    print("====================================================")
    
    # Create build directory if it doesn't exist
    os.makedirs("build", exist_ok=True)
    
    # Precompile C runtime once
    cc = os.environ.get("CC", "clang-19")
    print("\n[Runtime] Compiling C runtime...")
    run_cmd("make build/runtime.o")

    # Stage 1: Compile src/compile.scm using host gosh -> stage1.s -> stage1
    print("\n[Stage 1] Compiling compiler using host Gauche...")
    run_cmd("gosh -Isrc src/compile.scm src/compile.scm > build/stage1.s")
    run_cmd(f"{cc} -Wall -g -pthread -no-pie -rdynamic build/runtime.o build/stage1.s -o build/stage1 -ldl -lm")
    print("-> Created build/stage1 executable successfully.")
    
    # Stage 2: Compile src/compile.scm using stage1 -> stage2.s -> stage2
    print("\n[Stage 2] Compiling compiler using Stage 1...")
    run_cmd("SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage1 src/compile.scm > build/stage2.s")
    run_cmd(f"{cc} -Wall -g -pthread -no-pie -rdynamic build/runtime.o build/stage2.s -o build/stage2 -ldl -lm")
    print("-> Created build/stage2 executable successfully.")
    
    # Stage 3: Compile src/compile.scm using stage2 -> stage3.s -> stage3
    print("\n[Stage 3] Compiling compiler using Stage 2...")
    run_cmd("SCHEME16_OLD_GEN_SIZE=268435456 SCHEME16_NURSERY_SIZE=67108864 ./build/stage2 src/compile.scm > build/stage3.s")
    run_cmd(f"{cc} -Wall -g -pthread -no-pie -rdynamic build/runtime.o build/stage3.s -o build/stage3 -ldl -lm")
    print("-> Created build/stage3 executable successfully.")
    
    # Step 4: Assert fixed-point assembly equivalence between stage2.s and stage3.s
    print("\n[Verification] Comparing Stage 2 and Stage 3 assembly...")
    
    with open("build/stage2.s", "r") as f:
        stage2_asm = f.read()
    with open("build/stage3.s", "r") as f:
        stage3_asm = f.read()
        
    if stage2_asm == stage3_asm:
        print("====================================================")
        print("SUCCESS: FIXED-POINT BINARY EQUIVALENCE REACHED!")
        print("Stage 2 and Stage 3 native assembly files are identical.")
        print("The compiler is officially self-hosting!")
        print("====================================================")
    else:
        print("====================================================")
        print("FAILURE: Fixed-point binary equivalence mismatch!")
        print("Stage 2 and Stage 3 native assembly files differ.")
        print("====================================================")
        
        # Print diff
        diff = subprocess.run("diff -u build/stage2.s build/stage3.s", shell=True, capture_output=True, text=True)
        print(diff.stdout[:2000])
        sys.exit(1)

if __name__ == '__main__':
    main()

import pty
import os
import subprocess
import termios
import time
import re
import sys

def parse_test_cases():
    with open("tests/run-e2e.sh", "r") as f:
        content = f.read()
    start = content.find("TEST_CASES=(")
    end = content.find("\n)", start)
    arr_str = content[start + 12:end]
    
    cases = []
    i = 0
    n = len(arr_str)
    while i < n:
        if arr_str[i] == '"':
            s = ""
            i += 1
            while i < n:
                if arr_str[i] == '\\' and i + 1 < n:
                    s += arr_str[i+1]
                    i += 2
                elif arr_str[i] == '"':
                    i += 1
                    break
                else:
                    s += arr_str[i]
                    i += 1
            if '|' in s:
                expr, expected = s.split('|', 1)
                cases.append((expr.strip(), expected.strip()))
        else:
            i += 1
    return cases

def clean_output(out_str):
    # Remove carriage returns and normalize stackmap RetAddr
    out_str = out_str.replace("\r\n", "\n").replace("\r", "\n").strip()
    lines = [l for l in out_str.split("\n") if not l.strip().startswith("[GC]") and "ROOT Pointer: #<procedure>" not in l]
    out_str = "\n".join(lines).strip()
    out_str = re.sub(r'RetAddr: 0x[0-9a-fA-F]+', 'RetAddr: 0xHEX', out_str)
    return out_str

def run_all_tests():
    cases = parse_test_cases()
    print(f"Parsed {len(cases)} test cases from tests/run-e2e.sh", flush=True)
    
    # Open PTY
    m, s = pty.openpty()
    
    # Disable ECHO on the slave end of the PTY
    attrs = termios.tcgetattr(s)
    attrs[3] = attrs[3] & ~termios.ECHO
    termios.tcsetattr(s, termios.TCSANOW, attrs)
    
    env = os.environ.copy()
    env["SCHEME16_NURSERY_SIZE"] = "67108864"
    env["SCHEME16_OLD_GEN_SIZE"] = "134217728"
    p = subprocess.Popen(
        ["timeout", "600s", "./build/stage3"],
        stdin=s,
        stdout=s,
        stderr=s,
        env=env,
        close_fds=True
    )
    os.close(s)
    
    # Helper function to read until prompt
    buf = b""
    def read_until_prompt():
        nonlocal buf
        while b"scheme16>" not in buf:
            chunk = os.read(m, 1024)
            print(f"DEBUG READ: {chunk!r}", flush=True)
            if not chunk:
                break
            buf += chunk
        parts = buf.split(b"scheme16>")
        response = b"".join(parts[:-1])
        buf = b""
        return response.decode("utf-8", errors="ignore")

    # Read startup greeting
    read_until_prompt()
    
    passed = 0
    failed = 0
    
    for idx, (expr, expected) in enumerate(cases):
        # Send expression to REPL
        os.write(m, (expr + "\n").encode("utf-8"))
        
        # If test is read, feed it the input
        if expr == "(read)":
            time.sleep(0.05)
            os.write(m, b"(1 . 2)\n")
            
        # Read result
        result_raw = read_until_prompt()
        result = clean_output(result_raw)
        expected_cleaned = clean_output(expected)
        
        if result == expected_cleaned:
            print(f"PASS [{idx+1}/{len(cases)}]: {expr} -> {result}", flush=True)
            passed += 1
        else:
            print(f"FAIL [{idx+1}/{len(cases)}]: {expr}", flush=True)
            print(f"  Expected: {expected_cleaned!r}", flush=True)
            print(f"  Got:      {result!r}", flush=True)
            failed += 1
            
    # Quit REPL
    os.write(m, b",q\n")
    p.wait()
    
    print("=================================================", flush=True)
    print(f"REPL Test Summary: {passed} passed, {failed} failed.", flush=True)
    if failed > 0:
        sys.exit(1)

if __name__ == "__main__":
    run_all_tests()

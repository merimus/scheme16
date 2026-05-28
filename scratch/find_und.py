import re

with open("build/compiler-expanded.scm") as f:
    content = f.read()

for m in re.finditer(r"[^']_", content):
    start = max(0, m.start() - 30)
    end = min(len(content), m.end() + 30)
    print(f"Found at {m.start()}: {content[start:end]!r}")

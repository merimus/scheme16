import re

with open("build/compiler-expanded.scm", "r") as f:
    content = f.read()

for match in re.finditer("list\?", content):
    start = max(0, match.start() - 100)
    end = min(len(content), match.end() + 100)
    print("MATCH:")
    print(content[start:end])
    print("-" * 50)

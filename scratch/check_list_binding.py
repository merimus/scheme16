import re

# A simple S-expression parser in Python
def parse_sexpr(text):
    tokens = re.findall(r'\(|\)|"[^"\\]*(?:\\.[^"\\]*)*"|;[^\n]*|[^\s()]+', text)
    stack = [[]]
    for token in tokens:
        if token.startswith(';'):
            continue
        if token == '(':
            new_list = []
            stack[-1].append(new_list)
            stack.append(new_list)
        elif token == ')':
            if len(stack) > 1:
                stack.pop()
        else:
            # Atom
            if token.startswith('"') and token.endswith('"'):
                stack[-1].append(('string', token[1:-1]))
            elif token.isdigit() or (token.startswith('-') and token[1:].isdigit()):
                stack[-1].append(('int', int(token)))
            else:
                stack[-1].append(('symbol', token))
    return stack[0][0]

with open("build/compiler-expanded.scm", "r") as f:
    content = f.read()

ast = parse_sexpr(content)

def find_symbol(node, target, path=[]):
    if isinstance(node, list):
        for idx, child in enumerate(node):
            find_symbol(child, target, path + [idx])
    elif isinstance(node, tuple) and node[0] == 'symbol' and node[1] == target:
        print(f"Found symbol {target} at index path {path}")
        # Let's print the enclosing structures
        curr = ast
        for step in path[:-1]:
            if isinstance(curr, list):
                print(f" -> List of length {len(curr)}, head: {curr[0] if curr else 'empty'}")
                curr = curr[step]
        print(f" -> Leaf: {curr}")
        print("=" * 40)

find_symbol(ast, "list?")

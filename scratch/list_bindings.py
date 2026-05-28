import re

with open("build/compiler-expanded.scm", "r") as f:
    content = f.read()

# Let's parse the bindings: (letrec ((var1 val1) (var2 val2) ...) body)
# We can find the first '(' after 'letrec' and count parentheses to find the bindings block
start_idx = content.find("(letrec (")
if start_idx != -1:
    bindings_start = start_idx + len("(letrec (")
    # Count matching parens for the bindings list
    depth = 1
    idx = bindings_start
    while depth > 0 and idx < len(content):
        if content[idx] == '(':
            depth += 1
        elif content[idx] == ')':
            depth -= 1
        idx += 1
    
    bindings_block = content[bindings_start:idx-1]
    # Now, let's find all (var_name ...) inside bindings_block
    # Each binding looks like: (name (lambda ...)) or (name (cons ...))
    # Let's find the names by looking for '(' followed by a symbol
    bindings_list = []
    i = 0
    while i < len(bindings_block):
        if bindings_block[i] == '(':
            # Found a binding start, find the name
            i += 1
            while i < len(bindings_block) and bindings_block[i].isspace():
                i += 1
            name_start = i
            while i < len(bindings_block) and not bindings_block[i].isspace() and bindings_block[i] not in '()':
                i += 1
            name = bindings_block[name_start:i]
            if name:
                bindings_list.append(name)
            # Skip to the end of this binding (matching parens)
            depth = 1
            while depth > 0 and i < len(bindings_block):
                if bindings_block[i] == '(':
                    depth += 1
                elif bindings_block[i] == ')':
                    depth -= 1
                i += 1
        else:
            i += 1
            
    print("Found bindings:", sorted(list(set(bindings_list))))
else:
    print("No letrec found")

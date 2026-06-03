import gdb

def decode_value(val):
    return decode_value_inner(val, set(), 0)

def decode_value_inner(val, visited, depth):
    # Ensure it's treated as a signed 64-bit integer
    val = int(val)
    if val & (1 << 63):
        val -= (1 << 64)
        
    if val == 0x2F:
        return "#f"
    elif val == 0x6F:
        return "#t"
    elif val == 0x13:
        return "()"
    elif val == 63:  # 0x3F
        return "#<eof>"
    
    # Fixnum check
    if (val & 7) == 0:
        signed_val = val >> 3
        return str(signed_val)
        
    # Heap Pointer check
    elif (val & 7) == 1:
        payload_addr = val - 1
        
        # Prevent infinite recursion / cycles
        if payload_addr in visited:
            return f"#<cycle-ref 0x{val & 0xffffffffffffffff:x}>"
        if depth > 10:
            return "..."
            
        visited.add(payload_addr)
        
        # Read the header: located 8 bytes before payload
        try:
            header_val = int(gdb.parse_and_eval(f"*(uint64_t*)({payload_addr} - 8)"))
        except gdb.error as e:
            return f"#<invalid-heap-ptr 0x{val & 0xffffffffffffffff:x} (error: {e})>"
            
        type_tag = header_val & 15
        payload_size = header_val >> 4
        
        if type_tag == 0: # TYPE_PAIR
            try:
                car = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr})"))
                cdr = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr} + 8)"))
                return f"({decode_value_inner(car, visited.copy(), depth + 1)} . {decode_value_inner(cdr, visited.copy(), depth + 1)})"
            except gdb.error:
                return f"#<pair at 0x{payload_addr:x}>"
        elif type_tag == 1: # TYPE_CLOSURE
            captured_count = (payload_size // 8) - 1
            try:
                code_ptr = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr})"))
                sym = gdb.execute(f"info symbol {code_ptr}", to_string=True).strip()
                if "No symbol" in sym:
                    sym = f"0x{code_ptr:x}"
                else:
                    sym = sym.split()[0]
                
                captured = []
                for i in range(captured_count):
                    cap_val = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr} + 8 + {i*8})"))
                    captured.append(decode_value_inner(cap_val, visited.copy(), depth + 1))
                return f"#<closure code={sym} captured=[{', '.join(captured)}]>"
            except gdb.error:
                return f"#<closure at 0x{payload_addr:x}>"
        elif type_tag == 2: # TYPE_STRING
            try:
                inf = gdb.selected_inferior()
                s_bytes = bytearray()
                addr = payload_addr
                while len(s_bytes) < 1000:
                    b = inf.read_memory(addr, 1)[0]
                    if b == 0:
                        break
                    s_bytes.append(b)
                    addr += 1
                return f'"{s_bytes.decode("utf-8", errors="replace")}"'
            except Exception as e:
                return f"#<string at 0x{payload_addr:x} error: {e}>"
        elif type_tag == 3: # TYPE_CONTINUATION
            return f"#<continuation size={payload_size}>"
        elif type_tag == 4: # TYPE_VECTOR
            element_count = payload_size // 8
            elements = []
            try:
                for i in range(element_count):
                    if i >= 10:
                        elements.append("...")
                        break
                    el_val = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr} + {i*8})"))
                    elements.append(decode_value_inner(el_val, visited.copy(), depth + 1))
                return f"#({ ' '.join(elements) })"
            except gdb.error:
                return f"#<vector size={element_count} at 0x{payload_addr:x}>"
        elif type_tag == 5: # TYPE_BYTEVECTOR
            try:
                inf = gdb.selected_inferior()
                b_data = inf.read_memory(payload_addr, min(payload_size, 20))
                b_list = [str(int(b)) for b in b_data]
                if payload_size > 20:
                    b_list.append("...")
                return f"#u8({ ' '.join(b_list) })"
            except Exception:
                return f"#<bytevector size={payload_size} at 0x{payload_addr:x}>"
        elif type_tag == 6: # TYPE_FLONUM
            try:
                fl_val = float(gdb.parse_and_eval(f"*(double*)({payload_addr})"))
                return str(fl_val)
            except gdb.error:
                return f"#<flonum at 0x{payload_addr:x}>"
        elif type_tag == 7: # TYPE_PORT
            try:
                name_ptr = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr} + 8)"))
                name_str = decode_value_inner(name_ptr, visited.copy(), depth + 1)
                return f"#<port name={name_str}>"
            except gdb.error:
                return f"#<port at 0x{payload_addr:x}>"
        elif type_tag == 8: # TYPE_RATIONAL
            try:
                num = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr})"))
                den = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr} + 8)"))
                return f"{decode_value_inner(num, visited.copy(), depth + 1)}/{decode_value_inner(den, visited.copy(), depth + 1)}"
            except gdb.error:
                return f"#<rational at 0x{payload_addr:x}>"
        elif type_tag == 9: # TYPE_COMPLEX
            try:
                real = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr})"))
                imag = int(gdb.parse_and_eval(f"*(intptr_t*)({payload_addr} + 8)"))
                imag_str = decode_value_inner(imag, visited.copy(), depth + 1)
                sign_str = ""
                is_positive = False
                if (imag & 7) == 0:
                    imag_val = imag >> 3
                    if imag_val & (1 << 60):
                        imag_val -= (1 << 61)
                    if imag_val >= 0:
                        is_positive = True
                elif (imag & 7) == 1:
                    try:
                        imag_header = int(gdb.parse_and_eval(f"*(uint64_t*)({imag - 1} - 8)"))
                        if (imag_header & 15) == 6:
                            imag_fl = float(gdb.parse_and_eval(f"*(double*)({imag - 1})"))
                            if imag_fl >= 0.0:
                                is_positive = True
                    except gdb.error:
                        pass
                if is_positive:
                    sign_str = "+"
                return f"{decode_value_inner(real, visited.copy(), depth + 1)}{sign_str}{imag_str}i"
            except gdb.error:
                return f"#<complex at 0x{payload_addr:x}>"
        else:
            return f"#<unknown-heap type={type_tag} size={payload_size} at 0x{payload_addr:x}>"
            
    # Symbol check
    elif (val & 0xFF) == 0x1F:
        sym_id = val >> 8
        try:
            static_count = 0
            while True:
                ptr_val = int(gdb.parse_and_eval(f"symbol_names[{static_count}]"))
                if ptr_val == 0:
                    break
                static_count += 1
            
            if sym_id < static_count:
                sym_name_ptr = int(gdb.parse_and_eval(f"symbol_names[{sym_id}]"))
                inf = gdb.selected_inferior()
                s_bytes = bytearray()
                addr = sym_name_ptr
                while len(s_bytes) < 1000:
                    b = inf.read_memory(addr, 1)[0]
                    if b == 0:
                        break
                    s_bytes.append(b)
                    addr += 1
                return s_bytes.decode("utf-8", errors="replace")
            else:
                dyn_idx = sym_id - static_count
                dyn_name_ptr = int(gdb.parse_and_eval(f"dynamic_symbols[{dyn_idx}]"))
                inf = gdb.selected_inferior()
                s_bytes = bytearray()
                addr = dyn_name_ptr
                while len(s_bytes) < 1000:
                    b = inf.read_memory(addr, 1)[0]
                    if b == 0:
                        break
                    s_bytes.append(b)
                    addr += 1
                return s_bytes.decode("utf-8", errors="replace")
        except gdb.error as e:
            return f"#<symbol ID={sym_id} (error: {e})>"
            
    else:
        return f"#<unknown 0x{val & 0xffffffffffffffff:x}>"

def load_stackmaps():
    stackmaps = {}
    try:
        map_count_val = gdb.parse_and_eval("scheme_stackmaps[0]")
        map_count = int(map_count_val)
    except gdb.error:
        return stackmaps
    
    for i in range(map_count):
        base_idx = 1 + i * 4
        try:
            label = int(gdb.parse_and_eval(f"scheme_stackmaps[{base_idx}]"))
            local_count = int(gdb.parse_and_eval(f"scheme_stackmaps[{base_idx + 1}]"))
            frame_size = int(gdb.parse_and_eval(f"scheme_stackmaps[{base_idx + 2}]"))
            arg_count = int(gdb.parse_and_eval(f"scheme_stackmaps[{base_idx + 3}]"))
            stackmaps[label] = (local_count, frame_size, arg_count)
        except gdb.error:
            break
            
    try:
        so_count = int(gdb.parse_and_eval("dynamic_so_count"))
        for j in range(so_count):
            so_maps_ptr = int(gdb.parse_and_eval(f"dynamic_so_stackmaps[{j}]"))
            if so_maps_ptr != 0:
                dyn_count = int(gdb.parse_and_eval(f"*(uint64_t*){so_maps_ptr}"))
                for i in range(dyn_count):
                    addr_label = so_maps_ptr + 8 + i * 32
                    label = int(gdb.parse_and_eval(f"*(uint64_t*){addr_label}"))
                    local_count = int(gdb.parse_and_eval(f"*(uint64_t*)({addr_label} + 8)"))
                    frame_size = int(gdb.parse_and_eval(f"*(uint64_t*)({addr_label} + 16)"))
                    arg_count = int(gdb.parse_and_eval(f"*(uint64_t*)({addr_label} + 24)"))
                    stackmaps[label] = (local_count, frame_size, arg_count)
    except gdb.error:
        pass
        
    return stackmaps

class SchemePrint(gdb.Command):
    """Print a Scheme16 tagged value."""
    def __init__(self):
        super(SchemePrint, self).__init__("scheme-print", gdb.COMMAND_USER)
        
    def invoke(self, arg, from_tty):
        if not arg:
            print("Usage: scheme-print <expression>")
            return
        try:
            val_expr = gdb.parse_and_eval(arg)
            try:
                val = int(val_expr.cast(gdb.lookup_type("intptr_t")))
            except gdb.error:
                val = int(val_expr.cast(gdb.lookup_type("long")))
            print(decode_value(val))
        except gdb.error as e:
            print(f"Error: {e}")

class SchemeBacktrace(gdb.Command):
    """Print Scheme backtrace using stackmaps."""
    def __init__(self):
        super(SchemeBacktrace, self).__init__("scheme-backtrace", gdb.COMMAND_USER)
        
    def invoke(self, arg, from_tty):
        try:
            rbp_val = int(gdb.parse_and_eval("$rbp"))
            stack_bottom = int(gdb.parse_and_eval("scheme_stack_bottom"))
        except gdb.error as e:
            print(f"Error accessing stack/registers (is the program running?): {e}")
            return
            
        if rbp_val == 0:
            print("No active frame (RBP is 0).")
            return
            
        stackmaps = load_stackmaps()
        print(f"Loaded {len(stackmaps)} stackmap entries.")
        print("--- Scheme Backtrace Start ---")
        
        callee_frame = rbp_val
        try:
            curr = int(gdb.parse_and_eval(f"*(void**){callee_frame}"))
        except gdb.error:
            print("Failed to read frame chain from RBP.")
            return
            
        frame_num = 0
        while curr != 0:
            try:
                ret_addr = int(gdb.parse_and_eval(f"*((void**){callee_frame} + 1)"))
            except gdb.error:
                print("Failed to read return address.")
                break
                
            sym_info = gdb.execute(f"info symbol {ret_addr}", to_string=True).strip()
            if "No symbol" in sym_info:
                sym_info = f"0x{ret_addr:x}"
            else:
                sym_info = sym_info.split()[0]
                
            sm = stackmaps.get(ret_addr, None)
            if sm is not None:
                local_count, frame_size, arg_count = sm
                print(f"#{frame_num} RetAddr: 0x{ret_addr:x} ({sym_info})")
                print(f"   Locals: {local_count}, FrameSize: {frame_size}, Args: {arg_count}")
                
                # Print active local slots
                for j in range(local_count):
                    try:
                        slot_addr = curr - 8 * (j + 1)
                        val = int(gdb.parse_and_eval(f"*(intptr_t*){slot_addr}"))
                        print(f"      Local[-{j+1}] (0x{slot_addr:x}): {decode_value(val)}")
                    except gdb.error:
                        print(f"      Local[-{j+1}] error reading slot")
                        
                # Print active argument slots
                for j in range(arg_count):
                    try:
                        slot_addr = curr - 8 * (frame_size + 1 + j)
                        val = int(gdb.parse_and_eval(f"*(intptr_t*){slot_addr}"))
                        print(f"      Arg[-{frame_size + 1 + j}] (0x{slot_addr:x}): {decode_value(val)}")
                    except gdb.error:
                        print(f"      Arg[-{frame_size + 1 + j}] error reading slot")
            else:
                print(f"#{frame_num} RetAddr: 0x{ret_addr:x} ({sym_info}) -- [No stackmap registered]")
                
            if curr == stack_bottom:
                print("Reached scheme_stack_bottom.")
                break
                
            callee_frame = curr
            try:
                curr = int(gdb.parse_and_eval(f"*(void**){callee_frame}"))
            except gdb.error:
                print("Failed to follow frame pointer chain.")
                break
            frame_num += 1
            
        print("--- Scheme Backtrace End ---")

class SchemeHeap(gdb.Command):
    """Print Scheme16 Heap statistics."""
    def __init__(self):
        super(SchemeHeap, self).__init__("scheme-heap", gdb.COMMAND_USER)
        
    def invoke(self, arg, from_tty):
        try:
            n_start = int(gdb.parse_and_eval("nursery_start"))
            n_end = int(gdb.parse_and_eval("nursery_end"))
            r15_val = int(gdb.parse_and_eval("$r15"))
            
            og_start = int(gdb.parse_and_eval("old_gen_active_start"))
            og_free = int(gdb.parse_and_eval("old_gen_active_free"))
            og_end = int(gdb.parse_and_eval("old_gen_active_end"))
            
            og_in_start = int(gdb.parse_and_eval("old_gen_inactive_start"))
            og_in_end = int(gdb.parse_and_eval("old_gen_inactive_end"))
        except gdb.error as e:
            print(f"Error accessing heap variables (is the program running?): {e}")
            return
            
        print("--- Scheme16 Heap Statistics ---")
        if n_start != 0:
            n_cap = n_end - n_start
            n_used = r15_val - n_start if (n_start <= r15_val <= n_end) else 0
            n_pct = (n_used / n_cap) * 100 if n_cap > 0 else 0
            print(f"Nursery:")
            print(f"  Bounds: 0x{n_start:x} - 0x{n_end:x}")
            print(f"  FreePtr ($r15): 0x{r15_val:x}")
            print(f"  Used: {n_used} / {n_cap} bytes ({n_pct:.2f}%)")
        else:
            print("Nursery: Not initialized")
            
        if og_start != 0:
            og_cap = og_end - og_start
            og_used = og_free - og_start
            og_pct = (og_used / og_cap) * 100 if og_cap > 0 else 0
            print(f"Active Old Gen:")
            print(f"  Bounds: 0x{og_start:x} - 0x{og_end:x}")
            print(f"  FreePtr: 0x{og_free:x}")
            print(f"  Used: {og_used} / {og_cap} bytes ({og_pct:.2f}%)")
        else:
            print("Active Old Gen: Not initialized")
            
        if og_in_start != 0:
            ogi_cap = og_in_end - og_in_start
            print(f"Inactive Old Gen:")
            print(f"  Bounds: 0x{og_in_start:x} - 0x{og_in_end:x}")
            print(f"  Capacity: {ogi_cap} bytes")
        else:
            print("Inactive Old Gen: Not initialized")

# Register the commands
SchemePrint()
SchemeBacktrace()
SchemeHeap()

# Add aliases
class SchemePrintAlias(gdb.Command):
    def __init__(self):
        super(SchemePrintAlias, self).__init__("sprint", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-print {arg}", from_tty)

class SchemePrintAliasShort(gdb.Command):
    def __init__(self):
        super(SchemePrintAliasShort, self).__init__("sp", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-print {arg}", from_tty)

class SchemeBacktraceAlias(gdb.Command):
    def __init__(self):
        super(SchemeBacktraceAlias, self).__init__("sbt", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-backtrace", from_tty)

class SchemeHeapAlias(gdb.Command):
    def __init__(self):
        super(SchemeHeapAlias, self).__init__("sheap", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-heap", from_tty)

SchemePrintAlias()
SchemePrintAliasShort()
SchemeBacktraceAlias()
SchemeHeapAlias()
print("Loaded Scheme16 GDB Extensions: scheme-print (sprint, sp), scheme-backtrace (sbt), scheme-heap (sheap)")

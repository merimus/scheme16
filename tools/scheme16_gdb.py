import gdb
import struct

symbols_cache = {}
cached_static_count = None

def get_static_symbol_count():
    global cached_static_count
    if cached_static_count is not None:
        return cached_static_count
    try:
        val = int(gdb.parse_and_eval("static_symbol_count"))
        if val > 0:
            cached_static_count = val
            return val
    except gdb.error:
        pass
    
    # Fallback to linear scan of symbol_names
    try:
        count = 0
        while True:
            ptr_val = int(gdb.parse_and_eval(f"symbol_names[{count}]"))
            if ptr_val == 0:
                break
            count += 1
        cached_static_count = count
        return count
    except gdb.error:
        cached_static_count = 0
        return 0

def lookup_debug_symbol_name(addr):
    try:
        count = int(gdb.parse_and_eval("scheme_debug_symbols_count"))
        inf = gdb.selected_inferior()
        table_addr = int(gdb.parse_and_eval("scheme_debug_symbol_table"))
        best_name = None
        best_dist = 0xffffffffffffffff
        for i in range(count):
            entry_addr_ptr = table_addr + i * 16
            name_ptr_ptr = entry_addr_ptr + 8
            code_addr = struct.unpack("<Q", inf.read_memory(entry_addr_ptr, 8))[0]
            name_ptr = struct.unpack("<Q", inf.read_memory(name_ptr_ptr, 8))[0]
            if addr >= code_addr and (addr - code_addr) < best_dist:
                best_dist = addr - code_addr
                s_bytes = bytearray()
                cur = name_ptr
                while len(s_bytes) < 500:
                    b = bytes(inf.read_memory(cur, 1))[0]
                    if b == 0:
                        break
                    s_bytes.append(b)
                    cur += 1
                best_name = s_bytes.decode("utf-8", errors="replace")
        return best_name
    except Exception:
        return None

def decode_symbol(sym_id):
    if sym_id in symbols_cache:
        return symbols_cache[sym_id]
        
    static_count = get_static_symbol_count()
    
    try:
        inf = gdb.selected_inferior()
        if sym_id < static_count:
            sym_name_ptr = int(gdb.parse_and_eval(f"symbol_names[{sym_id}]"))
            if sym_name_ptr != 0:
                s_bytes = bytearray()
                addr = sym_name_ptr
                while len(s_bytes) < 1000:
                    b = bytes(inf.read_memory(addr, 1))[0]
                    if b == 0:
                        break
                    s_bytes.append(b)
                    addr += 1
                name = s_bytes.decode("utf-8", errors="replace")
                symbols_cache[sym_id] = name
                return name
        else:
            dyn_idx = sym_id - static_count
            dyn_name_ptr = int(gdb.parse_and_eval(f"dynamic_symbols[{dyn_idx}]"))
            if dyn_name_ptr != 0:
                s_bytes = bytearray()
                addr = dyn_name_ptr
                while len(s_bytes) < 1000:
                    b = bytes(inf.read_memory(addr, 1))[0]
                    if b == 0:
                        break
                    s_bytes.append(b)
                    addr += 1
                name = s_bytes.decode("utf-8", errors="replace")
                symbols_cache[sym_id] = name
                return name
    except Exception as e:
        return f"#<symbol ID={sym_id} (error: {e})>"
        
    return f"#<symbol ID={sym_id}>"

def decode_value(val):
    return decode_value_inner(val, set(), 0)

def decode_value_inner(val, visited, depth):
    # Ensure it's treated as a signed 64-bit integer
    val = int(val) & 0xffffffffffffffff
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
        if depth > 4:
            return "..."
            
        visited.add(payload_addr)
        
        try:
            inf = gdb.selected_inferior()
            # Read the header: located 8 bytes before payload
            header_bytes = inf.read_memory(payload_addr - 8, 8)
            header_val = struct.unpack("<Q", header_bytes)[0]
        except Exception as e:
            return f"#<invalid-heap-ptr 0x{val & 0xffffffffffffffff:x} (error: {e})>"
            
        type_tag = header_val & 15
        payload_size = header_val >> 4
        
        if type_tag == 0: # TYPE_PAIR
            try:
                pair_bytes = inf.read_memory(payload_addr, 16)
                car, cdr = struct.unpack("<qq", pair_bytes)
                return f"({decode_value_inner(car, visited.copy(), depth + 1)} . {decode_value_inner(cdr, visited.copy(), depth + 1)})"
            except Exception:
                return f"#<pair at 0x{payload_addr:x}>"
        elif type_tag == 1: # TYPE_CLOSURE
            captured_count = (payload_size // 8) - 1
            try:
                code_ptr_bytes = inf.read_memory(payload_addr, 8)
                code_ptr = struct.unpack("<q", code_ptr_bytes)[0]
                sym = gdb.execute(f"info symbol {code_ptr}", to_string=True).strip()
                if "No symbol" in sym:
                    sym = f"0x{code_ptr:x}"
                else:
                    sym = sym.split()[0]
                
                closure_maps = load_closure_maps()
                fvs = closure_maps.get(code_ptr, None)
                
                captured = []
                if captured_count > 0:
                    cap_bytes = inf.read_memory(payload_addr + 8, captured_count * 8)
                    for i in range(captured_count):
                        cap_val = struct.unpack("<q", cap_bytes[i*8 : i*8 + 8])[0]
                        val_str = decode_value_inner(cap_val, visited.copy(), depth + 1)
                        if fvs is not None and i < len(fvs):
                            captured.append(f"{fvs[i]}={val_str}")
                        else:
                            captured.append(val_str)
                return f"#<closure code={sym} captured=[{', '.join(captured)}]>"
            except Exception:
                return f"#<closure at 0x{payload_addr:x}>"
        elif type_tag == 2: # TYPE_STRING
            try:
                s_bytes = bytearray()
                addr = payload_addr
                while len(s_bytes) < 1000:
                    b = bytes(inf.read_memory(addr, 1))[0]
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
                read_count = min(element_count, 10)
                if read_count > 0:
                    elements_bytes = inf.read_memory(payload_addr, read_count * 8)
                    for i in range(read_count):
                        el_val = struct.unpack("<q", elements_bytes[i*8 : i*8 + 8])[0]
                        elements.append(decode_value_inner(el_val, visited.copy(), depth + 1))
                if element_count > 10:
                    elements.append("...")
                return f"#({ ' '.join(elements) })"
            except Exception:
                return f"#<vector size={element_count} at 0x{payload_addr:x}>"
        elif type_tag == 5: # TYPE_BYTEVECTOR
            try:
                b_data = inf.read_memory(payload_addr, min(payload_size, 20))
                b_list = [str(int(b)) for b in b_data]
                if payload_size > 20:
                    b_list.append("...")
                return f"#u8({ ' '.join(b_list) })"
            except Exception:
                return f"#<bytevector size={payload_size} at 0x{payload_addr:x}>"
        elif type_tag == 6: # TYPE_FLONUM
            try:
                fl_bytes = inf.read_memory(payload_addr, 8)
                fl_val = struct.unpack("<d", fl_bytes)[0]
                return str(fl_val)
            except Exception:
                return f"#<flonum at 0x{payload_addr:x}>"
        elif type_tag == 7: # TYPE_PORT
            try:
                port_bytes = inf.read_memory(payload_addr + 8, 8)
                name_ptr = struct.unpack("<q", port_bytes)[0]
                name_str = decode_value_inner(name_ptr, visited.copy(), depth + 1)
                return f"#<port name={name_str}>"
            except Exception:
                return f"#<port at 0x{payload_addr:x}>"
        elif type_tag == 8: # TYPE_RATIONAL
            try:
                rational_bytes = inf.read_memory(payload_addr, 16)
                num, den = struct.unpack("<qq", rational_bytes)
                return f"{decode_value_inner(num, visited.copy(), depth + 1)}/{decode_value_inner(den, visited.copy(), depth + 1)}"
            except Exception:
                return f"#<rational at 0x{payload_addr:x}>"
        elif type_tag == 9: # TYPE_COMPLEX
            try:
                complex_bytes = inf.read_memory(payload_addr, 16)
                real, imag = struct.unpack("<qq", complex_bytes)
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
                        imag_header_bytes = inf.read_memory(imag - 1 - 8, 8)
                        imag_header = struct.unpack("<Q", imag_header_bytes)[0]
                        if (imag_header & 15) == 6:
                            imag_fl_bytes = inf.read_memory(imag - 1, 8)
                            imag_fl = struct.unpack("<d", imag_fl_bytes)[0]
                            if imag_fl >= 0.0:
                                is_positive = True
                    except Exception:
                        pass
                if is_positive:
                    sign_str = "+"
                return f"{decode_value_inner(real, visited.copy(), depth + 1)}{sign_str}{imag_str}i"
            except Exception:
                return f"#<complex at 0x{payload_addr:x}>"
        elif type_tag == 13: # TYPE_BIGNUM
            try:
                sign_bytes = inf.read_memory(payload_addr, 8)
                sign = struct.unpack("<q", sign_bytes)[0]
                n_limbs = (payload_size - 8) // 4
                limbs_bytes = inf.read_memory(payload_addr + 8, n_limbs * 4)
                limbs = struct.unpack(f"<{n_limbs}I", limbs_bytes)
                val_int = 0
                for i, limb in enumerate(limbs):
                    val_int += limb * (2 ** (32 * i))
                val_int *= sign
                return str(val_int)
            except Exception:
                return f"#<bignum at 0x{payload_addr:x}>"
        else:
            return f"#<unknown-heap type={type_tag} size={payload_size} at 0x{payload_addr:x}>"
            
    # Symbol check
    elif (val & 0xFF) == 0x1F:
        sym_id = val >> 8
        return decode_symbol(sym_id)
            
    else:
        return f"#<unknown 0x{val & 0xffffffffffffffff:x}>"

def load_stackmaps():
    stackmaps = {}
    try:
        inf = gdb.selected_inferior()
        addr = int(gdb.parse_and_eval("&scheme_stackmaps"))
        count_bytes = inf.read_memory(addr, 8)
        map_count = struct.unpack("<Q", count_bytes)[0]
    except gdb.error:
        return stackmaps
    
    if map_count > 0:
        try:
            entries_bytes = inf.read_memory(addr + 8, map_count * 32)
            for i in range(map_count):
                offset = i * 32
                label, local_count, frame_size, arg_count = struct.unpack("<QQQQ", entries_bytes[offset:offset+32])
                stackmaps[label] = (local_count, frame_size, arg_count)
        except Exception:
            pass
            
    try:
        so_count = int(gdb.parse_and_eval("dynamic_so_count"))
        if so_count > 0:
            so_maps_array_addr = int(gdb.parse_and_eval("&dynamic_so_stackmaps"))
            so_maps_ptrs_bytes = inf.read_memory(so_maps_array_addr, so_count * 8)
            for j in range(so_count):
                so_maps_ptr = struct.unpack("<Q", so_maps_ptrs_bytes[j*8 : j*8 + 8])[0]
                if so_maps_ptr != 0:
                    dyn_count_bytes = inf.read_memory(so_maps_ptr, 8)
                    dyn_count = struct.unpack("<Q", dyn_count_bytes)[0]
                    if dyn_count > 0:
                        dyn_entries_bytes = inf.read_memory(so_maps_ptr + 8, dyn_count * 32)
                        for i in range(dyn_count):
                            offset = i * 32
                            label, local_count, frame_size, arg_count = struct.unpack("<QQQQ", dyn_entries_bytes[offset : offset + 32])
                            stackmaps[label] = (local_count, frame_size, arg_count)
    except gdb.error:
        pass
        
    return stackmaps

def load_closure_maps():
    closure_maps = {}
    try:
        inf = gdb.selected_inferior()
        addr = int(gdb.parse_and_eval("&scheme_closure_maps"))
        count_bytes = inf.read_memory(addr, 8)
        map_count = struct.unpack("<Q", count_bytes)[0]
    except gdb.error:
        map_count = 0
    
    if map_count > 0:
        try:
            # Each entry is 24 bytes: label (8 bytes), fvs_ptr (8 bytes), count (8 bytes)
            entries_bytes = inf.read_memory(addr + 8, map_count * 24)
            for i in range(map_count):
                offset = i * 24
                label, fvs_ptr, count = struct.unpack("<QQQ", entries_bytes[offset : offset + 24])
                
                fvs = []
                if count > 0 and fvs_ptr != 0:
                    fvs_ptrs_bytes = inf.read_memory(fvs_ptr, count * 8)
                    fvs_ptrs = struct.unpack(f"<{count}Q", fvs_ptrs_bytes)
                    for fv_str_ptr in fvs_ptrs:
                        s_bytes = bytearray()
                        s_addr = fv_str_ptr
                        while len(s_bytes) < 100:
                            b = bytes(inf.read_memory(s_addr, 1))[0]
                            if b == 0:
                                break
                            s_bytes.append(b)
                            s_addr += 1
                        fvs.append(s_bytes.decode("utf-8", errors="replace"))
                closure_maps[label] = fvs
        except Exception:
            pass
            
    try:
        so_count = int(gdb.parse_and_eval("dynamic_so_count"))
        if so_count > 0:
            so_maps_array_addr = int(gdb.parse_and_eval("&dynamic_so_closure_maps"))
            so_maps_ptrs_bytes = inf.read_memory(so_maps_array_addr, so_count * 8)
            for j in range(so_count):
                so_maps_ptr = struct.unpack("<Q", so_maps_ptrs_bytes[j*8 : j*8 + 8])[0]
                if so_maps_ptr != 0:
                    dyn_count_bytes = inf.read_memory(so_maps_ptr, 8)
                    dyn_count = struct.unpack("<Q", dyn_count_bytes)[0]
                    if dyn_count > 0:
                        dyn_entries_bytes = inf.read_memory(so_maps_ptr + 8, dyn_count * 24)
                        for i in range(dyn_count):
                            offset = i * 24
                            label, fvs_ptr, count = struct.unpack("<QQQ", dyn_entries_bytes[offset : offset + 24])
                            
                            fvs = []
                            if count > 0 and fvs_ptr != 0:
                                fvs_ptrs_bytes = inf.read_memory(fvs_ptr, count * 8)
                                fvs_ptrs = struct.unpack(f"<{count}Q", fvs_ptrs_bytes)
                                for fv_str_ptr in fvs_ptrs:
                                    s_bytes = bytearray()
                                    s_addr = fv_str_ptr
                                    while len(s_bytes) < 100:
                                        b = bytes(inf.read_memory(s_addr, 1))[0]
                                        if b == 0:
                                            break
                                        s_bytes.append(b)
                                        s_addr += 1
                                    fvs.append(s_bytes.decode("utf-8", errors="replace"))
                            closure_maps[label] = fvs
    except gdb.error:
        pass
        
    return closure_maps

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
            inf = gdb.selected_inferior()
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
            curr_bytes = inf.read_memory(callee_frame, 8)
            curr = struct.unpack("<Q", curr_bytes)[0]
        except Exception:
            print("Failed to read frame chain from RBP.")
            return
            
        frame_num = 0
        frames = []
        while curr != 0:
            try:
                ret_addr_bytes = inf.read_memory(callee_frame + 8, 8)
                ret_addr = struct.unpack("<Q", ret_addr_bytes)[0]
            except Exception:
                break
                
            frames.append((frame_num, ret_addr, curr, callee_frame))
                
            if curr == stack_bottom:
                break
                
            callee_frame = curr
            try:
                curr_bytes = inf.read_memory(callee_frame, 8)
                curr = struct.unpack("<Q", curr_bytes)[0]
            except Exception:
                break
            frame_num += 1

        total_frames = len(frames)
        print(f"Total Scheme stack frames: {total_frames}")

        def print_frame_at_index(idx):
            f_num, r_addr, frame_rbp, parent_rbp = frames[idx]
            
            dbg_sym = lookup_debug_symbol_name(r_addr)
            if dbg_sym:
                sym_info = dbg_sym
            else:
                sym_info = gdb.execute(f"info symbol {r_addr}", to_string=True).strip()
                if "No symbol" in sym_info:
                    sym_info = f"0x{r_addr:x}"
                else:
                    sym_info = sym_info.split()[0]
                
            sm = stackmaps.get(r_addr, None)
            if sm is not None:
                l_count, f_size, a_count = sm
                print(f"#{f_num} RetAddr: 0x{r_addr:x} ({sym_info})")
                print(f"   Locals: {l_count}, FrameSize: {f_size}, Args: {a_count}")
                
                for j in range(l_count):
                    try:
                        slot_addr = frame_rbp - 8 * (j + 1)
                        val_bytes = inf.read_memory(slot_addr, 8)
                        val = struct.unpack("<q", val_bytes)[0]
                        print(f"      Local[-{j+1}] (0x{slot_addr:x}): {decode_value(val)}")
                    except Exception:
                        print(f"      Local[-{j+1}] error reading slot")
                        
                for j in range(a_count):
                    try:
                        slot_addr = frame_rbp - 8 * (f_size + 1 + j)
                        val_bytes = inf.read_memory(slot_addr, 8)
                        val = struct.unpack("<q", val_bytes)[0]
                        print(f"      Arg[-{f_size + 1 + j}] (0x{slot_addr:x}): {decode_value(val)}")
                    except Exception:
                        print(f"      Arg[-{f_size + 1 + j}] error reading slot")
            else:
                print(f"#{f_num} RetAddr: 0x{r_addr:x} ({sym_info}) -- [No stackmap registered]")

        if total_frames <= 60:
            for i in range(total_frames):
                print_frame_at_index(i)
        else:
            for i in range(30):
                print_frame_at_index(i)
            print(f"\n... [{total_frames - 60} frames omitted] ...\n")
            for i in range(total_frames - 30, total_frames):
                print_frame_at_index(i)
            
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

class SchemeClosure(gdb.Command):
    """Inspect a Scheme16 closure structure and its captured free variables."""
    def __init__(self):
        super(SchemeClosure, self).__init__("scheme-closure", gdb.COMMAND_USER)
        
    def invoke(self, arg, from_tty):
        if not arg:
            print("Usage: scheme-closure <expression>")
            return
        try:
            val_expr = gdb.parse_and_eval(arg)
            try:
                val = int(val_expr.cast(gdb.lookup_type("intptr_t")))
            except gdb.error:
                val = int(val_expr.cast(gdb.lookup_type("long")))
        except gdb.error as e:
            print(f"Error: {e}")
            return
            
        if (val & 7) != 1:
            print(f"Error: Value {decode_value(val)} (0x{val:x}) is not a heap pointer.")
            return
            
        payload_addr = val - 1
        inf = gdb.selected_inferior()
        try:
            header_bytes = inf.read_memory(payload_addr - 8, 8)
            header_val = struct.unpack("<Q", header_bytes)[0]
        except Exception as e:
            print(f"Error reading heap object header at 0x{payload_addr-8:x}: {e}")
            return
            
        type_tag = header_val & 15
        payload_size = header_val >> 4
        
        if type_tag != 1:
            print(f"Error: Object at 0x{payload_addr:x} is not a closure (type tag is {type_tag}, expected 1).")
            return
            
        captured_count = (payload_size // 8) - 1
        
        try:
            code_ptr_bytes = inf.read_memory(payload_addr, 8)
            code_ptr = struct.unpack("<q", code_ptr_bytes)[0]
        except Exception as e:
            print(f"Error reading closure code pointer: {e}")
            return
            
        sym = gdb.execute(f"info symbol {code_ptr}", to_string=True).strip()
        if "No symbol" in sym:
            sym_name = f"0x{code_ptr:x}"
        else:
            sym_name = sym.split()[0]
            
        print(f"Closure at 0x{payload_addr:x} (code={sym_name})")
        print(f"   Header: 0x{header_val:x} (TYPE_CLOSURE, size={payload_size} bytes)")
        print(f"   Captured Variables ({captured_count}):")
        
        closure_maps = load_closure_maps()
        fvs = closure_maps.get(code_ptr, None)
        
        if captured_count > 0:
            try:
                cap_bytes = inf.read_memory(payload_addr + 8, captured_count * 8)
                for i in range(captured_count):
                    cap_val = struct.unpack("<q", cap_bytes[i*8 : i*8 + 8])[0]
                    decoded = decode_value(cap_val)
                    slot_addr = payload_addr + 8 + i * 8
                    
                    fv_name = fvs[i] if (fvs is not None and i < len(fvs)) else f"slot_{i}"
                    print(f"      Slot[{i}] ({fv_name}) (0x{slot_addr:x}): {decoded} (0x{cap_val & 0xffffffffffffffff:x})")
            except Exception as e:
                print(f"      Error reading captured payload: {e}")
        else:
            print("      [None]")

# Register the commands
SchemePrint()
SchemeBacktrace()
SchemeHeap()
SchemeClosure()

def validate_scheme_value(val, inf, n_start, n_end, og_start, og_end, og_in_start, og_in_end):
    val = int(val)
    if val & (1 << 63):
        val -= (1 << 64)
        
    if val in (0x2F, 0x6F, 0x13, 63):
        return True, "constant"
    if (val & 7) == 0:
        return True, "fixnum"
    if (val & 0xFF) == 0x1F:
        return True, "symbol"
    if (val & 7) == 1:
        payload_addr = val - 1
        # 1. Alignment check
        if (payload_addr & 7) != 0:
            return False, f"misaligned heap pointer (address 0x{payload_addr:x})"
        # 2. Bounds check
        in_nursery = (n_start <= payload_addr < n_end) if n_start != 0 else False
        in_old_gen = (og_start <= payload_addr < og_end) if og_start != 0 else False
        in_old_gen_in = (og_in_start <= payload_addr < og_in_end) if og_in_start != 0 else False
        if not (in_nursery or in_old_gen or in_old_gen_in):
            return False, f"pointer out of heap bounds (0x{payload_addr:x})"
        # 3. Header check
        try:
            header_bytes = inf.read_memory(payload_addr - 8, 8)
            header = struct.unpack("<Q", header_bytes)[0]
            type_tag = header & 15
            payload_size = header >> 4
            if type_tag > 12: # TYPE_CONDVAR is 12
                return False, f"invalid header type tag {type_tag} at 0x{payload_addr - 8:x}"
            if payload_size > 1024 * 1024 * 64: # 64MB limit
                return False, f"suspiciously large payload size {payload_size} at 0x{payload_addr - 8:x}"
            return True, f"heap object (type={type_tag}, size={payload_size})"
        except Exception as e:
            return False, f"failed to read header at 0x{payload_addr - 8:x}: {e}"
            
    return False, f"invalid value representation 0x{val & 0xffffffffffffffff:x}"

class SchemeValidate(gdb.Command):
    """Validate all Scheme heap pointers and roots on active threads and stack."""
    def __init__(self):
        super(SchemeValidate, self).__init__("scheme-validate", gdb.COMMAND_USER)

    def invoke(self, arg, from_tty):
        try:
            inf = gdb.selected_inferior()
            n_start = int(gdb.parse_and_eval("nursery_start"))
            n_end = int(gdb.parse_and_eval("nursery_end"))

            og_start = int(gdb.parse_and_eval("old_gen_active_start"))
            og_end = int(gdb.parse_and_eval("old_gen_active_end"))

            og_in_start = int(gdb.parse_and_eval("old_gen_inactive_start"))
            og_in_end = int(gdb.parse_and_eval("old_gen_inactive_end"))

            active_count = int(gdb.parse_and_eval("active_thread_count"))
        except gdb.error as e:
            print(f"Error accessing runtime variables (is the program running?): {e}")
            return

        print("=== Scheme16 Heap Pointer & Roots Validation ===")
        print(f"Nursery: 0x{n_start:x} - 0x{n_end:x}")
        print(f"Active Old Gen: 0x{og_start:x} - 0x{og_end:x}")
        print(f"Inactive Old Gen: 0x{og_in_start:x} - 0x{og_in_end:x}")

        stackmaps = load_stackmaps()
        violations = 0

        for i in range(active_count):
            try:
                t_ptr = gdb.parse_and_eval(f"active_threads[{i}]")
                t = t_ptr.dereference()
                initialized = int(t["initialized"])
                if not initialized:
                    continue
                tid = int(t["sys_thread"])
                print(f"\nThread #{i} (pthread_t: {tid}):")
            except Exception as e:
                print(f"Error reading thread descriptor {i}: {e}")
                continue

            # Validate thread descriptor fields
            fields_to_check = [
                ("exception_handler", t["exception_handler"]),
                ("active_wind_handlers", t["active_wind_handlers"]),
                ("saved_rbx", t["saved_rbx"]),
                ("saved_r12", t["saved_r12"]),
                ("saved_r13", t["saved_r13"]),
            ]
            for name, field in fields_to_check:
                val = int(field)
                if val != 0 and (val & 7) == 1:
                    ok, msg = validate_scheme_value(val, inf, n_start, n_end, og_start, og_end, og_in_start, og_in_end)
                    if not ok:
                        print(f"  [VIOLATION] Thread root field '{name}' has invalid value: {msg}")
                        violations += 1

            # Determine rbp_val for stack trace
            curr_rbp = int(gdb.parse_and_eval("$rbp"))
            last_scheme_rbp = int(t["last_scheme_rbp"])
            saved_rbp = int(t["saved_rbp"])
            rbp_val = last_scheme_rbp if last_scheme_rbp != 0 else saved_rbp
            if rbp_val == 0:
                rbp_val = curr_rbp

            callee_frame = rbp_val
            try:
                curr_bytes = inf.read_memory(callee_frame, 8)
                curr = struct.unpack("<Q", curr_bytes)[0]
            except Exception:
                continue

            frame_num = 0
            while curr != 0:
                try:
                    ret_addr_bytes = inf.read_memory(callee_frame + 8, 8)
                    ret_addr = struct.unpack("<Q", ret_addr_bytes)[0]
                except Exception:
                    break

                sm = stackmaps.get(ret_addr, None)
                if sm is not None:
                    local_count, frame_size, arg_count = sm
                    # Validate active locals
                    for j in range(local_count):
                        try:
                            slot_addr = curr - 8 * (j + 1)
                            val_bytes = inf.read_memory(slot_addr, 8)
                            val = struct.unpack("<q", val_bytes)[0]
                            ok, msg = validate_scheme_value(val, inf, n_start, n_end, og_start, og_end, og_in_start, og_in_end)
                            if not ok:
                                print(f"  [VIOLATION] Frame #{frame_num} Local[-{j+1}] at 0x{slot_addr:x} invalid: {msg}")
                                violations += 1
                        except Exception:
                            pass
                    # Validate active arguments
                    for j in range(arg_count):
                        try:
                            slot_addr = curr - 8 * (frame_size + 1 + j)
                            val_bytes = inf.read_memory(slot_addr, 8)
                            val = struct.unpack("<q", val_bytes)[0]
                            ok, msg = validate_scheme_value(val, inf, n_start, n_end, og_start, og_end, og_in_start, og_in_end)
                            if not ok:
                                print(f"  [VIOLATION] Frame #{frame_num} Arg[-{frame_size + 1 + j}] at 0x{slot_addr:x} invalid: {msg}")
                                violations += 1
                        except Exception:
                            pass
                callee_frame = curr
                try:
                    curr_bytes = inf.read_memory(callee_frame, 8)
                    curr = struct.unpack("<Q", curr_bytes)[0]
                except Exception:
                    break
                frame_num += 1

        print(f"\nValidation complete. Total violations found: {violations}")

SchemeValidate()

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

class SchemeClosureAlias(gdb.Command):
    def __init__(self):
        super(SchemeClosureAlias, self).__init__("sclosure", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-closure {arg}", from_tty)

class SchemeClosureAliasShort(gdb.Command):
    def __init__(self):
        super(SchemeClosureAliasShort, self).__init__("sc", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-closure {arg}", from_tty)

class SchemeValidateAlias(gdb.Command):
    def __init__(self):
        super(SchemeValidateAlias, self).__init__("svalidate", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-validate", from_tty)

class SchemeValidateAliasShort(gdb.Command):
    def __init__(self):
        super(SchemeValidateAliasShort, self).__init__("sval", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        gdb.execute(f"scheme-validate", from_tty)

SchemePrintAlias()
SchemePrintAliasShort()
SchemeBacktraceAlias()
SchemeHeapAlias()
SchemeClosureAlias()
SchemeClosureAliasShort()
SchemeValidateAlias()
SchemeValidateAliasShort()
print("Loaded Scheme16 GDB Extensions: scheme-print (sprint, sp), scheme-backtrace (sbt), scheme-heap (sheap), scheme-closure (sclosure, sc), scheme-validate (svalidate, sval)")

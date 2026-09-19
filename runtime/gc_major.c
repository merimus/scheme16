// Stop-The-World (STW) Major/Minor GC, Forwarding, and Card Table Scanning

int is_in_nursery(void* ptr) REQUIRES(thread_table_mutex) {
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->nursery_start && (uint8_t*)ptr >= t->nursery_start && (uint8_t*)ptr < t->nursery_end) {
            return 1;
        }
    }
    for (int i = 0; i < retired_nursery_count; i++) {
        if ((uint8_t*)ptr >= retired_nurseries[i].start && (uint8_t*)ptr < retired_nurseries[i].end) {
            return 1;
        }
    }
    return 0;
}

int should_forward(void* ptr) REQUIRES(thread_table_mutex) {
    if (is_in_nursery(ptr)) {
        return 1;
    }
    if (gc_in_compacting_resize && old_gen_inactive_start &&
        (uint8_t*)ptr >= old_gen_inactive_start && (uint8_t*)ptr < old_gen_inactive_end) {
        return 1;
    }
    if (gc_in_major_cycle && (uint8_t*)ptr >= old_gen_active_start && (uint8_t*)ptr < old_gen_active_end) {
        return 1;
    }
    return 0;
}

int is_heap_ptr(intptr_t val) {
    return (val & HEAP_PTR_MASK) == HEAP_PTR_TAG;
}

int is_char(intptr_t val) {
    return (val & CHAR_MASK) == CHAR_TAG;
}

uint64_t get_object_alloc_size(uint64_t type, uint64_t payload_size) {
    if (type == TYPE_BYTEVECTOR || type == TYPE_BIGNUM) {
        return (payload_size + 7) & ~7;
    }
    if (type == TYPE_STRING) {
        return ((payload_size + 1) + 7) & ~7;
    }
    return (payload_size + 7) & ~7;
}

intptr_t forward(intptr_t val) REQUIRES(thread_table_mutex) {
    if (!is_heap_ptr(val)) return val;
    validate_heap_pointer(val, "forwarding val", NULL);

    void* old_ptr = UNTAG_HEAP_PTR(val);
    uint64_t* old_hdr_ptr = PAYLOAD_TO_HEADER_PTR(old_ptr);

    // Fast path: check active Old Gen first (avoids scanning thread nurseries for 90%+ of pointers!)
    if ((uint8_t*)old_hdr_ptr >= old_gen_active_start && (uint8_t*)old_hdr_ptr < old_gen_active_end) {
        if (gc_in_major_cycle) {
            uintptr_t off = (uint8_t*)old_hdr_ptr - old_gen_active_start;
            uint64_t card_idx = off >> GC_CARD_SHIFT;
            uint64_t bit_idx = (off >> 3) & 63;
            uint64_t mask = (1ULL << bit_idx);
            if ((gc_obj_start_bitmap[card_idx] & mask) != 0 && (gc_mark_bitmap[card_idx] & mask) == 0) {
                gc_mark_bitmap[card_idx] |= mask;
                gc_stats_objects_marked_in_place++;
                uint64_t header = *old_hdr_ptr;
                uint64_t payload_size = GET_PAYLOAD_SIZE(header);
                uint64_t type = header & HEAP_TYPE_MASK;
                uint64_t total_object_size = get_object_alloc_size(type, payload_size) + 8;
                immix_mark_lines_for_major_gc((uint8_t*)old_hdr_ptr, total_object_size);
                gc_push_scan_worklist((uint8_t*)old_hdr_ptr);
            }
        }
        return val;
    }

    int in_nursery = is_in_nursery(old_ptr);
    int in_compacting_old = (gc_in_compacting_resize && old_gen_inactive_start &&
                             (uint8_t*)old_ptr >= old_gen_inactive_start &&
                             (uint8_t*)old_ptr < old_gen_inactive_end);

    if (in_nursery || in_compacting_old) {
        uint64_t header = *old_hdr_ptr;
        if (header & (1ULL << 63)) {
            return (intptr_t)(header & ~(1ULL << 63));
        }

        uint64_t payload_size = GET_PAYLOAD_SIZE(header);
        uint64_t type = header & HEAP_TYPE_MASK;
        uint64_t alloc_size = get_object_alloc_size(type, payload_size);
        uint64_t total_object_size = alloc_size + 8;
        if (total_object_size > 256ULL * 1024 * 1024 || type > MAX_HEAP_TYPE) {
            fprintf(stderr, "\n[GC-DIAG] forward() corrupt header=0x%lx (type=%lu, payload=%lu) at old_hdr_ptr=%p (val=0x%lx, in_nursery=%d, in_compacting_old=%d, major=%d, old_active=[%p..%p], old_inactive=[%p..%p])\n",
                    (unsigned long)header, (unsigned long)type, (unsigned long)payload_size, old_hdr_ptr, (unsigned long)val,
                    in_nursery, in_compacting_old, gc_in_major_cycle,
                    old_gen_active_start, old_gen_active_end, old_gen_inactive_start, old_gen_inactive_end);
            _exit(1);
        }

        if (in_nursery) {
            gc_stats_objects_promoted++;
            for (int i = 0; i < active_thread_count; i++) {
                thread_t* t = active_threads[i];
                if (t && t->initialized && t->nursery_start &&
                    (uint8_t*)old_ptr >= t->nursery_start && (uint8_t*)old_ptr < t->nursery_end) {
                    t->bytes_promoted_this_cycle += total_object_size;
                    break;
                }
            }
        }

        uint8_t* target_addr = immix_allocate_old_gen(total_object_size);
        if (__builtin_expect(total_object_size == 24, 1)) {
            uint64_t* dst64 = (uint64_t*)target_addr;
            dst64[0] = old_hdr_ptr[0];
            dst64[1] = old_hdr_ptr[1];
            dst64[2] = old_hdr_ptr[2];
        } else {
            memcpy(target_addr, old_hdr_ptr, total_object_size);
        }

        intptr_t new_val = TAG_HEAP_PTR(target_addr + 8);
        *old_hdr_ptr = ((uint64_t)new_val) | (1ULL << 63);

        if (gc_in_major_cycle) {
            uintptr_t off = target_addr - old_gen_active_start;
            uint64_t card_idx = off >> GC_CARD_SHIFT;
            uint64_t bit_idx = (off >> 3) & 63;
            gc_mark_bitmap[card_idx] |= (1ULL << bit_idx);
            immix_mark_lines_for_major_gc(target_addr, total_object_size);
        }

        gc_push_scan_worklist(target_addr);
        return new_val;
    }

    return val;
}

void scheme_push_exception_handler(intptr_t handler) {
    thread_t* self = current_thread_descriptor;
    self->exception_handler = allocate_pair(handler, self->exception_handler);
}

void scheme_pop_exception_handler(void) {
    thread_t* self = current_thread_descriptor;
    if (self->exception_handler != SCHEME_FALSE_VAL) { // not #f
        intptr_t* payload = (intptr_t*)UNTAG_HEAP_PTR(self->exception_handler);
        self->exception_handler = payload[1]; // cdr
    }
}

intptr_t scheme_get_current_handler(void) {
    thread_t* self = current_thread_descriptor;
    if (self->exception_handler == SCHEME_FALSE_VAL) return SCHEME_FALSE_VAL; // #f
    intptr_t* payload = (intptr_t*)UNTAG_HEAP_PTR(self->exception_handler);
    return payload[0]; // car
}

intptr_t scheme_get_active_winds(void) {
    thread_t* self = current_thread_descriptor;
    return self->active_wind_handlers;
}

void scheme_set_active_winds(intptr_t winds) {
    thread_t* self = current_thread_descriptor;
    self->active_wind_handlers = winds;
}

intptr_t scheme_capture_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid) {
    uint8_t* free_ptr = r15;
    thread_t* self = current_thread_descriptor;
    
    intptr_t stack_bytes = (uint8_t*)scheme_stack_bottom - (uint8_t*)scheme_rsp;
    if (stack_bytes < 0) {
        fprintf(stderr, "Fatal Error: Stack underflow/corruption in continuation capture!\n");
        exit(1);
    }
    stack_bytes = (stack_bytes + 7) & ~7;
    
    int stack_words = stack_bytes / 8;
    int payload_words = CONTINUATION_METADATA_WORDS + stack_words;
    int total_bytes = (payload_words + 1) * 8;
    
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_bytes > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in continuation capture even after GC!\n");
            exit(1);
        }
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(payload_words * sizeof(intptr_t), TYPE_CONTINUATION, asid);
    
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    payload[CONTINUATION_SLOT_RBP] = (intptr_t)scheme_rbp;
    payload[CONTINUATION_SLOT_RSP] = (intptr_t)scheme_rsp;
    payload[CONTINUATION_SLOT_STACK_BYTES] = (intptr_t)stack_bytes;
    payload[CONTINUATION_SLOT_RET_ADDR] = ret_addr;
    payload[CONTINUATION_SLOT_STACK_BOTTOM] = (intptr_t)scheme_stack_bottom;
    
    payload[CONTINUATION_SLOT_SAVED_RBX] = self->saved_rbx;
    payload[CONTINUATION_SLOT_SAVED_R12] = self->saved_r12;
    payload[CONTINUATION_SLOT_SAVED_R13] = self->saved_r13;
    
    payload[CONTINUATION_SLOT_EX_HANDLER] = self->exception_handler;
    
    memcpy(&payload[CONTINUATION_SLOT_STACK_DATA], scheme_rsp, stack_bytes);
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

intptr_t scheme_capture_downward_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid) {
    uint8_t* free_ptr = r15;
    thread_t* self = current_thread_descriptor;
    int payload_words = DOWNWARD_CONTINUATION_WORDS;
    int total_bytes = (payload_words + 1) * 8;
    
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_bytes > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in downward continuation capture!\n");
            exit(1);
        }
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(payload_words * sizeof(intptr_t), TYPE_DOWNWARD_CONTINUATION, asid);
    
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    payload[DOWNWARD_CONT_SLOT_RBP] = (intptr_t)scheme_rbp;
    payload[DOWNWARD_CONT_SLOT_RSP] = (intptr_t)scheme_rsp;
    payload[DOWNWARD_CONT_SLOT_RET_ADDR] = ret_addr;
    payload[DOWNWARD_CONT_SLOT_STACK_BOTTOM] = (intptr_t)scheme_stack_bottom;
    payload[DOWNWARD_CONT_SLOT_EX_HANDLER] = self->exception_handler;
    payload[DOWNWARD_CONT_SLOT_SAVED_RBX] = self->saved_rbx;
    payload[DOWNWARD_CONT_SLOT_SAVED_R12] = self->saved_r12;
    payload[DOWNWARD_CONT_SLOT_SAVED_R13] = self->saved_r13;
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

void scheme_restore_continuation(intptr_t cont_obj, intptr_t val) {
    uint64_t header = GET_OBJECT_HEADER(cont_obj);
    uint64_t type = header & HEAP_TYPE_MASK;
    intptr_t* payload = (intptr_t*)UNTAG_HEAP_PTR(cont_obj);
    intptr_t* scheme_rbp = (intptr_t*)payload[CONTINUATION_SLOT_RBP];
    intptr_t* scheme_rsp = (intptr_t*)payload[CONTINUATION_SLOT_RSP];
    thread_t* self = current_thread_descriptor;

    if (type == TYPE_DOWNWARD_CONTINUATION) {
        intptr_t ret_addr = payload[DOWNWARD_CONT_SLOT_RET_ADDR];
        void* current_rbp;
        asm volatile("movq %%rbp, %0" : "=r"(current_rbp));
        
        if (scheme_rsp == NULL || (uintptr_t)current_rbp > (uintptr_t)scheme_rbp) {
            fprintf(stderr, "Fatal Error: Downward continuation escaped dynamic extent!\n");
            exit(1);
        }
        
        self->exception_handler = payload[DOWNWARD_CONT_SLOT_EX_HANDLER];
        in_c_runtime = 0;

        register intptr_t* r_rsp asm("r8") = scheme_rsp;
        register intptr_t* r_rbp asm("r9") = scheme_rbp;
        register intptr_t r_val asm("rax") = val;
        register intptr_t r_ret asm("rdx") = ret_addr;
        register intptr_t r_rbx asm("rbx") = payload[DOWNWARD_CONT_SLOT_SAVED_RBX];
        register intptr_t r_r12 asm("r12") = payload[DOWNWARD_CONT_SLOT_SAVED_R12];
        register intptr_t r_r13 asm("r13") = payload[DOWNWARD_CONT_SLOT_SAVED_R13];
        asm volatile (
            "movq %0, %%rsp\n\t"
            "movq %1, %%rbp\n\t"
            "jmp *%3\n\t"
            :
            : "r"(r_rsp), "r"(r_rbp), "r"(r_val), "r"(r_ret), "r"(r_rbx), "r"(r_r12), "r"(r_r13)
            : "memory"
        );
    } else {
        intptr_t stack_bytes = payload[CONTINUATION_SLOT_STACK_BYTES];
        intptr_t ret_addr = payload[CONTINUATION_SLOT_RET_ADDR];
        
        self->exception_handler = payload[CONTINUATION_SLOT_EX_HANDLER];
        in_c_runtime = 0;
        
        void* stack_src = &payload[CONTINUATION_SLOT_STACK_DATA];
        intptr_t stack_words = stack_bytes >> 3;
        register void* r_src asm("rsi") = stack_src;
        register void* r_dst asm("rdi") = scheme_rsp;
        register intptr_t r_words asm("rcx") = stack_words;
        register intptr_t* r_rsp asm("r8") = scheme_rsp;
        register intptr_t* r_rbp asm("r9") = scheme_rbp;
        register intptr_t r_val asm("rax") = val;
        register intptr_t r_ret asm("rdx") = ret_addr;
        register intptr_t r_rbx asm("rbx") = payload[CONTINUATION_SLOT_SAVED_RBX];
        register intptr_t r_r12 asm("r12") = payload[CONTINUATION_SLOT_SAVED_R12];
        register intptr_t r_r13 asm("r13") = payload[CONTINUATION_SLOT_SAVED_R13];
        asm volatile (
            "movq %3, %%rsp\n\t"
            "cld\n\t"
            "rep movsq\n\t"
            "movq %3, %%rsp\n\t"
            "movq %4, %%rbp\n\t"
            "jmp *%6\n\t"
            :
            : "r"(r_src), "r"(r_dst), "r"(r_words), "r"(r_rsp), "r"(r_rbp), "r"(r_val), "r"(r_ret), "r"(r_rbx), "r"(r_r12), "r"(r_r13)
            : "memory"
        );
    }
}

intptr_t safe_call_scheme_entry(intptr_t (*entry)(void*, void*), void* nursery_start, void* nursery_end) {
    thread_t* self = current_thread_descriptor;
    void* caller_rbp = NULL;
    asm("movq %%rbp, %0" : "=r"(caller_rbp));
    if (self && self->ffi_depth > 0 && self->ffi_depth <= 16) {
        self->ffi_entry_bottom_rbp[self->ffi_depth - 1] = caller_rbp;
    }
    intptr_t res;
    asm volatile (
        "pushq %%rbx\n\t"
        "pushq %%r12\n\t"
        "pushq %%r13\n\t"
        "pushq %%r13\n\t"
        "xorq %%rbx, %%rbx\n\t"
        "xorq %%r12, %%r12\n\t"
        "xorq %%r13, %%r13\n\t"
        "call *%3\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%r15, 176(%%r11)\n\t"
        "popq %%r13\n\t"
        "popq %%r13\n\t"
        "popq %%r12\n\t"
        "popq %%rbx\n\t"
        : "=a"(res), "+D"(nursery_start), "+S"(nursery_end)
        : "d"(entry)
        : "rcx", "r8", "r9", "r10", "r11", "r14", "r15", "memory"
    );
    if (self && self->ffi_depth > 0 && self->ffi_depth <= 16) {
        self->ffi_entry_bottom_rbp[self->ffi_depth - 1] = NULL;
    }
    return res;
}

intptr_t call_scheme_procedure(intptr_t proc_val) {
    intptr_t* closure = (intptr_t*)UNTAG_HEAP_PTR(proc_val);
    void* entry_label = (void*)closure[0];
    
    register intptr_t r10_val asm("r10") = proc_val;
    register void* rdx_val asm("rdx") = entry_label;
    register intptr_t rax_val asm("rax") = 0;
    
    intptr_t res;
    asm volatile (
        "pushq %%rbx\n\t"
        "pushq %%r12\n\t"
        "pushq %%r13\n\t"
        "pushq %%r13\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq 176(%%r11), %%r15\n\t"
        "movq 184(%%r11), %%r14\n\t"
        "xorq %%rbx, %%rbx\n\t"
        "xorq %%r12, %%r12\n\t"
        "xorq %%r13, %%r13\n\t"
        "call *%2\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%r15, 176(%%r11)\n\t"
        "popq %%r13\n\t"
        "popq %%r13\n\t"
        "popq %%r12\n\t"
        "popq %%rbx\n\t"
        : "=a"(res), "+r"(r10_val), "+r"(rdx_val)
        : "r"(rax_val)
        : "rcx", "rsi", "rdi", "r8", "r9", "r11", "r14", "r15", "memory"
    );
    return res;
}

static inline __attribute__((always_inline)) intptr_t stw_forward_slot_cb(void* ctx, intptr_t val, const char* desc, intptr_t* slot_ptr) NO_THREAD_SAFETY_ANALYSIS {
    (void)ctx;
    validate_heap_pointer(val, desc, slot_ptr);
    return forward(val);
}

void trace_stack_for_thread(thread_t* t, void* rbp_val) REQUIRES(thread_table_mutex) {
    gc_trace_stack_for_thread_generic(t, rbp_val, stw_forward_slot_cb, NULL);
}

static void format_bytes(char* buf, size_t buf_size, uint64_t bytes) {
    if (bytes >= 1024ULL * 1024 * 1024) {
        double gb = (double)bytes / (1024.0 * 1024.0 * 1024.0);
        if (gb == (uint64_t)gb) snprintf(buf, buf_size, "%luGB", (uint64_t)gb);
        else snprintf(buf, buf_size, "%.1fGB", gb);
    } else if (bytes >= 1024ULL * 1024) {
        double mb = (double)bytes / (1024.0 * 1024.0);
        if (mb == (uint64_t)mb) snprintf(buf, buf_size, "%luMB", (uint64_t)mb);
        else snprintf(buf, buf_size, "%.1fMB", mb);
    } else if (bytes >= 1024ULL) {
        double kb = (double)bytes / 1024.0;
        if (kb == (uint64_t)kb) snprintf(buf, buf_size, "%luKB", (uint64_t)kb);
        else snprintf(buf, buf_size, "%.1fKB", kb);
    } else {
        snprintf(buf, buf_size, "%luB", bytes);
    }
}

void refresh_nursery_registers(thread_t* self) {
    if (!self) return;
    nursery_start = self->nursery_start;
    nursery_end = self->nursery_end;
    uint64_t safety_margin = (nursery_end - nursery_start) / 8;
    if (safety_margin > 8 * 1024 * 1024) {
        safety_margin = 8 * 1024 * 1024;
    }
    nursery_end_effective = nursery_end - safety_margin;
    self->nursery_end_effective = nursery_end_effective;
}

static uint64_t gc_calculate_total_nursery_bytes(void) REQUIRES(thread_table_mutex) {
    uint64_t total_nursery_size = 0;
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start) {
            total_nursery_size += (t->nursery_end - t->nursery_start);
        }
    }
    for (int i = 0; i < retired_nursery_count; i++) {
        total_nursery_size += (retired_nurseries[i].end - retired_nurseries[i].start);
    }
    return total_nursery_size;
}

static void gc_scan_single_object(uint8_t* scan) REQUIRES(thread_table_mutex) {
    gc_scan_single_object_generic(scan, stw_forward_slot_cb, mark_native_handle_live, NULL);
}

static void gc_drain_scan_worklist(void) REQUIRES(thread_table_mutex) {
    while (gc_scan_worklist_head < gc_scan_worklist_count) {
        uint8_t* hdr_addr = gc_scan_worklist[gc_scan_worklist_head++];
        gc_scan_single_object(hdr_addr);
    }
    gc_scan_worklist_head = 0;
    gc_scan_worklist_count = 0;
}

static void gc_scan_object_in_card_range(uint8_t* hdr_addr, uint8_t* card_start, uint8_t* card_end) REQUIRES(thread_table_mutex) {
    uint64_t header = *(uint64_t*)hdr_addr;
    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    uint64_t type = header & HEAP_TYPE_MASK;

    if (type == TYPE_STRING || type == TYPE_BYTEVECTOR || type == TYPE_BIGNUM || type == TYPE_FLONUM || type == TYPE_C_POINTER) {
        return; // Leaf object: contains no pointers
    }

    if (type == TYPE_VECTOR && payload_size > 64) {
        uint8_t* ptr_fields_start = hdr_addr + 8;
        uint8_t* ptr_fields_end = hdr_addr + 8 + payload_size;
        uint8_t* scan_lo = (ptr_fields_start > card_start) ? ptr_fields_start : card_start;
        uint8_t* scan_hi = (ptr_fields_end < card_end) ? ptr_fields_end : card_end;
        for (intptr_t* slot = (intptr_t*)scan_lo; (uint8_t*)slot < scan_hi; slot++) {
            intptr_t val = *slot;
            if (is_heap_ptr(val) && is_in_nursery((void*)(val - HEAP_PTR_TAG))) {
                validate_heap_pointer(val, "card table vector slot during minor GC", slot);
                *slot = forward(val);
            }
        }
        return;
    }

    gc_scan_single_object(hdr_addr);
}

static void gc_scan_dirty_cards(void) REQUIRES(thread_table_mutex) {
    uint64_t* card_words = (uint64_t*)gc_card_table;
    uint64_t limit_b = immix_highest_used_block + 1;
    if (limit_b > immix_block_count) limit_b = immix_block_count;
    uint64_t limit_cards = limit_b * (IMMIX_BLOCK_SIZE / GC_CARD_SIZE);
    if (limit_cards > gc_card_table_size) limit_cards = gc_card_table_size;
    uint64_t num_words = (limit_cards + 7) / 8;

    for (uint64_t w = 0; w < num_words; w++) {
        if (card_words[w] == 0) continue; // Fast 64-bit skip: 8 clean cards (4 KB) skipped in 1 cycle!
        uint64_t base_card = w * 8;
        for (uint64_t offset = 0; offset < 8; offset++) {
            uint64_t c = base_card + offset;
            if (c >= limit_cards) break;
            if (gc_card_table[c] == 0) continue;

            gc_card_table[c] = 0;
            gc_stats_dirty_cards_scanned++;

            uint8_t* card_start = old_gen_active_start + (c << GC_CARD_SHIFT);
            uint8_t* card_end = card_start + GC_CARD_SIZE;

            // 1. Check if an object started in a preceding card and spans into [card_start, card_end)
            if (c > 0) {
                for (intptr_t prev_c = (intptr_t)c - 1; prev_c >= 0; prev_c--) {
                    uint64_t prev_mask = gc_obj_start_bitmap[prev_c];
                    if (prev_mask != 0) {
                        int highest_bit = 63 - __builtin_clzll(prev_mask);
                        uint8_t* prev_hdr = old_gen_active_start + ((uint64_t)prev_c << GC_CARD_SHIFT) + ((uint64_t)highest_bit << 3);
                        uint64_t header = *(uint64_t*)prev_hdr;
                        uint64_t payload_size = GET_PAYLOAD_SIZE(header);
                        uint64_t type = header & HEAP_TYPE_MASK;
                        uint64_t total_size = get_object_alloc_size(type, payload_size) + 8;
                        if (prev_hdr + total_size > card_start) {
                            gc_scan_object_in_card_range(prev_hdr, card_start, card_end);
                        }
                        break;
                    }
                }
            }

            // 2. Scan all objects starting inside card c
            uint64_t start_mask = gc_obj_start_bitmap[c];
            while (start_mask != 0) {
                int bit = __builtin_ctzll(start_mask);
                uint8_t* hdr_addr = card_start + ((uint64_t)bit << 3);
                gc_scan_object_in_card_range(hdr_addr, card_start, card_end);
                start_mask &= start_mask - 1;
            }
        }
    }
}


void scheme_collect_garbage_internal(void) REQUIRES(thread_table_mutex) {
    struct timespec t_start, t_end;
    clock_gettime(CLOCK_MONOTONIC, &t_start);

    uint8_t* initial_old_gen_active_free = old_gen_active_free;
    uint64_t old_gen_used_before = old_gen_active_free >= old_gen_active_start
                                   ? (uint64_t)(old_gen_active_free - old_gen_active_start)
                                   : immix_total_allocated_bytes;
    uint64_t dirty_cards_before = gc_stats_dirty_cards_scanned;
    uint64_t promoted_objs_before = gc_stats_objects_promoted;
    uint64_t marked_objs_before = gc_stats_objects_marked_in_place;

    gc_cycle_count++;
    if (gc_verbose == -1) {
        gc_verbose = getenv("SCHEME16_GC_VERBOSE") ? 1 : 0;
    }
    if (gc_poison == -1) {
        gc_poison = getenv("SCHEME16_GC_POISON") ? 1 : 0;
    }
    if (gc_debug == -1) {
        gc_debug = getenv("SCHEME16_GC_DEBUG") ? 1 : 0;
    }
    if (gc_verbose == 1) {
        fprintf(stderr, "[GC] Collection cycle started (Major=%d). Active Old Gen Free/End: %p/%p\n",
                gc_in_major_cycle, old_gen_active_free, old_gen_active_end);
    }

    gc_reset_all_thread_tlabs();

    if (gc_in_major_cycle && !gc_in_compacting_resize) {
        memset(gc_mark_bitmap, 0, gc_card_table_size * sizeof(uint64_t));
        memset(gc_card_table, 0, gc_card_table_size);
        for (uint64_t b = 0; b < immix_block_count; b++) {
            memset(immix_blocks[b].mark_line_marks, 0, IMMIX_LINES_PER_BLOCK);
        }
    }

    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t) {
            t->bytes_promoted_this_cycle = 0;
            if (t->initialized && t->nursery_start) {
                t->nursery_cap_at_gc_start = (uint64_t)(t->nursery_end - t->nursery_start);
                t->nursery_used_at_gc_start = (t->nursery_free >= t->nursery_start && t->nursery_free <= t->nursery_end)
                                              ? (uint64_t)(t->nursery_free - t->nursery_start)
                                              : 0;
            } else {
                t->nursery_cap_at_gc_start = 0;
                t->nursery_used_at_gc_start = 0;
            }
        }
    }

    gc_scan_ffi_roots();

    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (is_heap_ptr(t->exception_handler)) {
            validate_heap_pointer(t->exception_handler, "thread exception handler during GC", &t->exception_handler);
            t->exception_handler = forward(t->exception_handler);
        }
        if (is_heap_ptr(t->active_wind_handlers)) {
            validate_heap_pointer(t->active_wind_handlers, "thread active wind handlers during GC", &t->active_wind_handlers);
            t->active_wind_handlers = forward(t->active_wind_handlers);
        }
        if (is_heap_ptr(t->thunk)) {
            validate_heap_pointer(t->thunk, "thread thunk root during GC", &t->thunk);
            t->thunk = forward(t->thunk);
        }
        if (is_heap_ptr(t->result)) {
            validate_heap_pointer(t->result, "thread result root during GC", &t->result);
            t->result = forward(t->result);
        }
        if (t->extra_root_stack_depth > 0) {
            for (int lvl = 0; lvl < t->extra_root_stack_depth && lvl < 8; lvl++) {
                intptr_t* lvl_roots = t->extra_root_stack_ptrs[lvl];
                int lvl_count = t->extra_root_stack_counts[lvl];
                if (lvl_roots && lvl_count > 0) {
                    for (int er = 0; er < lvl_count; er++) {
                        if (is_heap_ptr(lvl_roots[er])) {
                            lvl_roots[er] = forward(lvl_roots[er]);
                        }
                    }
                }
            }
        } else if (t->local_gc_extra_roots && t->local_gc_extra_root_count > 0) {
            for (int er = 0; er < t->local_gc_extra_root_count; er++) {
                if (is_heap_ptr(t->local_gc_extra_roots[er])) {
                    t->local_gc_extra_roots[er] = forward(t->local_gc_extra_roots[er]);
                }
            }
        }
        if (t->saved_context) {
            greg_t* gregs = t->saved_context->uc_mcontext.gregs;
            int reg_indices[] = {
                REG_RAX, REG_RBX, REG_RCX, REG_RDX, REG_RSI, REG_RDI,
                REG_RBP, REG_RSP, REG_R8, REG_R9, REG_R10, REG_R11,
                REG_R12, REG_R13, REG_R14, REG_R15
            };
            for (int r = 0; r < 16; r++) {
                int idx = reg_indices[r];
                intptr_t val = (intptr_t)gregs[idx];
                if (is_valid_heap_ptr(val)) {
                    validate_heap_pointer(val, "register root during GC", (void*)&gregs[idx]);
                    gregs[idx] = (greg_t)forward(val);
                }
            }
        }

        if (t->stack_bottom == NULL) {
            continue;
        }
        if (t->active_syscall_buffer_ptr && *(t->active_syscall_buffer_ptr)) {
            intptr_t* root_ptr = *(t->active_syscall_buffer_ptr);
            intptr_t val = *root_ptr;
            if (is_heap_ptr(val)) {
                validate_heap_pointer(val, "active syscall buffer root during GC", root_ptr);
                *root_ptr = forward(val);
            }
        }
        void* rbp_val;
        if (t == current_thread_descriptor) {
            asm("movq %%rbp, %0" : "=r"(rbp_val));
        } else if (t->last_scheme_rbp) {
            rbp_val = t->last_scheme_rbp;
        } else {
            rbp_val = t->saved_rbp;
        }
        trace_stack_for_thread(t, rbp_val);
    }

    extern intptr_t* scheme_global_roots[];
    intptr_t global_roots_count = (intptr_t)scheme_global_roots[0];
    for (intptr_t i = 1; i <= global_roots_count; i++) {
        intptr_t* root_ptr = scheme_global_roots[i];
        intptr_t val = *root_ptr;
        if (is_heap_ptr(val)) {
            validate_heap_pointer(val, "global variable root during GC", root_ptr);
            *root_ptr = forward(val);
        }
    }

    int dyn_so_limit = __atomic_load_n(&dynamic_so_count, __ATOMIC_ACQUIRE);
    if (dyn_so_limit > MAX_DYNAMIC_SO) dyn_so_limit = MAX_DYNAMIC_SO;
    for (int j = 0; j < dyn_so_limit; j++) {
        intptr_t** dyn_roots = __atomic_load_n(&dynamic_so_global_roots[j], __ATOMIC_ACQUIRE);
        if (!dyn_roots) continue;
        intptr_t dyn_count = (intptr_t)dyn_roots[0];
        for (intptr_t i = 1; i <= dyn_count; i++) {
            intptr_t* root_ptr = dyn_roots[i];
            intptr_t val = *root_ptr;
            if (is_heap_ptr(val)) {
                validate_heap_pointer(val, "dynamic/JIT global variable root during GC", root_ptr);
                *root_ptr = forward(val);
            }
        }
    }

    if (!gc_in_major_cycle) {
        // Scan dirty cards via Card Table & Object Start Bitmap
        gc_scan_dirty_cards();
    }

    // Drain per-thread remembered set slots (for Major GC, only static .data slots outside Old Gen need root scanning; all counts must be cleared!)
    for (int t_idx = 0; t_idx < active_thread_count; t_idx++) {
        thread_t* t = active_threads[t_idx];
        if (t && t->remembered_set_base && t->remembered_set_count_ptr) {
            intptr_t** rem_set = t->remembered_set_base;
            intptr_t rem_count = *(t->remembered_set_count_ptr);
            for (intptr_t i = 0; i < rem_count; i++) {
                intptr_t* slot_ptr = rem_set[i];
                if (gc_in_major_cycle) {
                    int in_active_old = ((uint8_t*)slot_ptr >= old_gen_active_start && (uint8_t*)slot_ptr < old_gen_active_end);
                    int in_inactive_old = (old_gen_inactive_start && (uint8_t*)slot_ptr >= old_gen_inactive_start && (uint8_t*)slot_ptr < old_gen_inactive_end);
                    if (in_active_old || in_inactive_old) {
                        continue;
                    }
                }
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val) && is_in_nursery((void*)(val - HEAP_PTR_TAG))) {
                    validate_heap_pointer(val, "remembered set slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
            *(t->remembered_set_count_ptr) = 0;
        }
    }

    // Drain transitive graph worklist
    gc_drain_scan_worklist();

    remembered_set_count = 0;

    if (gc_in_major_cycle) {
        immix_sweep_after_major_gc();
        sweep_native_handles(gc_cycle_count);
    }

    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start) {
            if (gc_poison == 1) {
                memset(t->nursery_start, 0x55, t->nursery_end - t->nursery_start);
            }
            t->nursery_free = t->nursery_start;
        }
    }

    for (int i = 0; i < retired_nursery_count; i++) {
        uint8_t* r_start = retired_nurseries[i].start;
        uint8_t* r_end = retired_nurseries[i].end;
        if (gc_poison == 1) {
            memset(r_start, 0x55, r_end - r_start);
        }
        if (pooled_nursery_count < MAX_POOLED_NURSERIES) {
            pooled_nurseries[pooled_nursery_count].start = r_start;
            pooled_nurseries[pooled_nursery_count].end = r_end;
            pooled_nursery_count++;
        } else {
            free(r_start);
        }
    }
    retired_nursery_count = 0;

    if (!gc_in_major_cycle) {
        for (int i = 0; i < active_thread_count; i++) {
            thread_t* t = active_threads[i];
            if (t && t->initialized && t->nursery_start) {
                uint64_t nursery_sz = t->nursery_end - t->nursery_start;
                double percent_moved = nursery_sz > 0 ? ((double)t->bytes_promoted_this_cycle / nursery_sz) * 100.0 : 0.0;

                if (gc_verbose == 1) {
                    char nursery_str[32];
                    format_bytes(nursery_str, sizeof(nursery_str), nursery_sz);
                    fprintf(stderr, "[GC] Thread %p: %.0f%% of %s moved to old gen\n", t, percent_moved, nursery_str);
                }

                uint64_t max_allowed_nursery = 64ULL * 1024 * 1024;
                if (old_gen_size / 8 < max_allowed_nursery) {
                    max_allowed_nursery = old_gen_size / 8;
                }
                if (percent_moved > 30.0 && nursery_sz * 2 <= max_allowed_nursery) {
                    t->consecutive_high_promotions++;
                    if (t->consecutive_high_promotions >= 2) {
                        uint64_t new_nursery_size = nursery_sz * 2;
                        uint8_t* new_ptr = malloc(new_nursery_size);
                        if (new_ptr) {
                            free(t->nursery_start);
                            t->nursery_start = new_ptr;
                            t->nursery_end = new_ptr + new_nursery_size;
                            t->nursery_free = new_ptr;
                            uint64_t margin = new_nursery_size / 8;
                            if (margin > 8 * 1024 * 1024) margin = 8 * 1024 * 1024;
                            t->nursery_end_effective = t->nursery_end - margin;
                            if (t == &main_thread) {
                                nursery_start = new_ptr;
                                nursery_end = t->nursery_end;
                                nursery_end_effective = t->nursery_end_effective;
                            }
                            char sz_str[32];
                            format_bytes(sz_str, sizeof(sz_str), new_nursery_size);
                            fprintf(stderr, "[GC] Doubled nursery size of thread %p to %s\n", t, sz_str);
                        } else {
                            fprintf(stderr, "[GC-WARNING] Failed to allocate memory to double nursery size of thread %p\n", t);
                        }
                        t->consecutive_high_promotions = 0;
                    }
                } else {
                    t->consecutive_high_promotions = 0;
                }
            }
        }
    }

    uint64_t old_gen_used = old_gen_active_free - old_gen_active_start;
    uint64_t old_gen_total = old_gen_active_end - old_gen_active_start;
    double percent_full = old_gen_total > 0 ? ((double)old_gen_used / old_gen_total) * 100.0 : 0.0;

    if (gc_verbose == 1) {
        if (gc_in_major_cycle) {
            fprintf(stderr, "[GC] %.0f%% of oldgen size full after Immix sweep\n", percent_full);
            if (percent_full > 70.0) {
                consecutive_high_old_gen_majors++;
                if (consecutive_high_old_gen_majors >= 2) {
                    old_gen_resize_pending = 1;
                    fprintf(stderr, "[GC] Old Gen fullness exceeded 70%% after two consecutive Major GCs. Resize pending...\n");
                    consecutive_high_old_gen_majors = 0;
                }
            } else {
                consecutive_high_old_gen_majors = 0;
            }
        } else {
            uint64_t bytes_moved = old_gen_active_free > initial_old_gen_active_free ? (old_gen_active_free - initial_old_gen_active_free) : 0;
            uint64_t total_nursery_size = gc_calculate_total_nursery_bytes();
            double combined_percent = total_nursery_size > 0 ? ((double)bytes_moved / total_nursery_size) * 100.0 : 0.0;
            char nursery_str[32];
            format_bytes(nursery_str, sizeof(nursery_str), total_nursery_size);
            fprintf(stderr, "[GC] %.0f%% of %s moved to old gen\n", combined_percent, nursery_str);
        }
    }

    refresh_nursery_registers(current_thread_descriptor);
    current_thread_descriptor->last_seen_gc_cycle = gc_cycle_count;

    clock_gettime(CLOCK_MONOTONIC, &t_end);
    double elapsed_ms = (t_end.tv_sec - t_start.tv_sec) * 1000.0 + (t_end.tv_nsec - t_start.tv_nsec) / 1000000.0;
    if (gc_in_major_cycle) {
        gc_stats_major_count++;
        gc_stats_major_time_ms += elapsed_ms;
        if (elapsed_ms > gc_stats_major_max_ms) gc_stats_major_max_ms = elapsed_ms;
    } else {
        gc_stats_minor_count++;
        gc_stats_minor_time_ms += elapsed_ms;
        if (elapsed_ms > gc_stats_minor_max_ms) gc_stats_minor_max_ms = elapsed_ms;
    }

    if (gc_trace_fp) {
        double ts_start_ms = gc_trace_rel_ms(&t_start);
        double ts_end_ms = gc_trace_rel_ms(&t_end);
        const char* gc_type_str = gc_in_compacting_resize ? "MAJOR_COMPACT" : (gc_in_major_cycle ? "MAJOR_IMMIX" : "MINOR");
        int trig_tid = current_thread_descriptor ? current_thread_descriptor->thread_index : 0;
        char trig_bench[64], trig_phase[32];
        gc_trace_sanitize_str(trig_bench, sizeof(trig_bench), current_thread_descriptor ? current_thread_descriptor->active_task_label : "main");
        gc_trace_sanitize_str(trig_phase, sizeof(trig_phase), current_thread_descriptor ? current_thread_descriptor->active_phase_label : "coord");

        uint64_t dirty_delta = gc_stats_dirty_cards_scanned - dirty_cards_before;
        uint64_t promoted_objs_delta = gc_stats_objects_promoted - promoted_objs_before;
        uint64_t marked_objs_delta = gc_stats_objects_marked_in_place - marked_objs_before;

        uint64_t total_promoted_bytes = 0;
        for (int i = 0; i < active_thread_count; i++) {
            if (active_threads[i]) total_promoted_bytes += active_threads[i]->bytes_promoted_this_cycle;
        }

        uint64_t limit_b = immix_highest_used_block + 1;
        if (limit_b > immix_block_count) limit_b = immix_block_count;
        uint64_t free_blks = (immix_block_count > limit_b) ? (immix_block_count - limit_b) : 0;
        uint64_t rec_blks = 0;
        uint64_t full_blks = 0;
        for (uint64_t b = 0; b < limit_b; b++) {
            uint8_t occ = 0;
            for (int l = 0; l < IMMIX_LINES_PER_BLOCK; l++) {
                if (immix_blocks[b].line_marks[l] != 0) occ++;
            }
            if (occ == 0) free_blks++;
            else if (occ < IMMIX_LINES_PER_BLOCK) rec_blks++;
            else full_blks++;
        }

        // Compute 64-bucket spatial heatmaps (active region and full heap)
        int heatmap_active[64];
        int heatmap_full[64];
        uint64_t active_span = limit_b < 64 ? 64 : limit_b;
        if (active_span > immix_block_count) active_span = immix_block_count;
        for (int k = 0; k < 64; k++) {
            uint64_t b0 = (k * active_span) / 64;
            uint64_t b1 = ((k + 1) * active_span) / 64;
            if (b1 <= b0) b1 = b0 + 1;
            uint64_t sum_lines = 0;
            uint64_t cnt_blocks = 0;
            for (uint64_t b = b0; b < b1 && b < immix_block_count; b++) {
                for (int l = 0; l < IMMIX_LINES_PER_BLOCK; l++) {
                    if (immix_blocks[b].line_marks[l] != 0) sum_lines++;
                }
                cnt_blocks++;
            }
            heatmap_active[k] = cnt_blocks > 0 ? (int)((sum_lines * 100) / (cnt_blocks * IMMIX_LINES_PER_BLOCK)) : 0;

            uint64_t fb0 = (k * immix_block_count) / 64;
            uint64_t fb1 = ((k + 1) * immix_block_count) / 64;
            if (fb1 <= fb0) fb1 = fb0 + 1;
            uint64_t fsum_lines = 0;
            uint64_t fcnt_blocks = 0;
            for (uint64_t b = fb0; b < fb1 && b < immix_block_count; b++) {
                if (b <= immix_highest_used_block) {
                    for (int l = 0; l < IMMIX_LINES_PER_BLOCK; l++) {
                        if (immix_blocks[b].line_marks[l] != 0) fsum_lines++;
                    }
                }
                fcnt_blocks++;
            }
            heatmap_full[k] = fcnt_blocks > 0 ? (int)((fsum_lines * 100) / (fcnt_blocks * IMMIX_LINES_PER_BLOCK)) : 0;
        }

        pthread_mutex_lock(&gc_trace_mutex);
        if (gc_trace_fp) {
            fprintf(gc_trace_fp,
                    "{\"event\":\"gc\",\"cycle\":%lu,\"type\":\"%s\",\"ts_start_ms\":%.3f,\"ts_end_ms\":%.3f,\"pause_ms\":%.3f,"
                    "\"trigger_tid\":%d,\"trigger_bench\":\"%s\",\"trigger_phase\":\"%s\","
                    "\"dirty_cards\":%lu,\"objects_promoted\":%lu,\"objects_marked\":%lu,\"bytes_promoted_total\":%lu,"
                    "\"old_gen_before\":%lu,\"old_gen_after\":%lu,\"old_gen_cap\":%lu,"
                    "\"immix_blocks\":{\"free\":%lu,\"recyclable\":%lu,\"full\":%lu,\"highest_used\":%lu,\"total\":%lu},"
                    "\"heatmap_active\":[",
                    (unsigned long)gc_cycle_count, gc_type_str, ts_start_ms, ts_end_ms, elapsed_ms,
                    trig_tid, trig_bench, trig_phase,
                    (unsigned long)dirty_delta, (unsigned long)promoted_objs_delta, (unsigned long)marked_objs_delta,
                    (unsigned long)total_promoted_bytes,
                    (unsigned long)old_gen_used_before, (unsigned long)old_gen_used, (unsigned long)old_gen_total,
                    (unsigned long)free_blks, (unsigned long)rec_blks, (unsigned long)full_blks,
                    (unsigned long)immix_highest_used_block, (unsigned long)immix_block_count);
            for (int k = 0; k < 64; k++) {
                fprintf(gc_trace_fp, "%s%d", k == 0 ? "" : ",", heatmap_active[k]);
            }
            fprintf(gc_trace_fp, "],\"heatmap_full\":[");
            for (int k = 0; k < 64; k++) {
                fprintf(gc_trace_fp, "%s%d", k == 0 ? "" : ",", heatmap_full[k]);
            }
            fprintf(gc_trace_fp, "],\"threads\":[");
            int first = 1;
            for (int i = 0; i < active_thread_count; i++) {
                thread_t* t = active_threads[i];
                if (!t || !t->initialized) continue;
                uint64_t cap_after = t->nursery_start ? (uint64_t)(t->nursery_end - t->nursery_start) : 0;
                char t_bench[64], t_phase[32];
                gc_trace_sanitize_str(t_bench, sizeof(t_bench), t->active_task_label);
                gc_trace_sanitize_str(t_phase, sizeof(t_phase), t->active_phase_label);
                fprintf(gc_trace_fp,
                        "%s{\"tid\":%d,\"state\":%d,\"bench\":\"%s\",\"phase\":\"%s\","
                        "\"used_before\":%lu,\"cap_before\":%lu,\"cap_after\":%lu,\"promoted\":%lu}",
                        first ? "" : ",", t->thread_index, (int)t->state, t_bench, t_phase,
                        (unsigned long)t->nursery_used_at_gc_start,
                        (unsigned long)t->nursery_cap_at_gc_start,
                        (unsigned long)cap_after,
                        (unsigned long)t->bytes_promoted_this_cycle);
                first = 0;
            }
            fprintf(gc_trace_fp, "]}\n");
            fflush(gc_trace_fp);
        }
        pthread_mutex_unlock(&gc_trace_mutex);
    }
}


// Per-Thread Parallel Minor GC Evacuation & Session Coordination

static void gc_push_local_scan_worklist(thread_t* self, uint8_t* hdr_addr) {
    if (self->local_scan_worklist_count >= self->local_scan_worklist_cap) {
        uint64_t new_cap = self->local_scan_worklist_cap == 0 ? 8192 : self->local_scan_worklist_cap * 2;
        uint8_t** new_list = (uint8_t**)realloc(self->local_scan_worklist, new_cap * sizeof(uint8_t*));
        if (!new_list) {
            fprintf(stderr, "Fatal: Out of memory growing local GC scan worklist\n");
            exit(1);
        }
        self->local_scan_worklist = new_list;
        self->local_scan_worklist_cap = new_cap;
    }
    self->local_scan_worklist[self->local_scan_worklist_count++] = hdr_addr;
}

intptr_t evacuate_value_local(thread_t* self, intptr_t val) {
    if (!is_heap_ptr(val)) return val;
    void* old_ptr = UNTAG_HEAP_PTR(val);
    if ((uint8_t*)old_ptr < self->nursery_start || (uint8_t*)old_ptr >= self->nursery_end) {
        return val;
    }

    uint64_t* old_hdr_ptr = PAYLOAD_TO_HEADER_PTR(old_ptr);
    uint64_t header = *old_hdr_ptr;
    if (header & (1ULL << 63)) {
        return (intptr_t)(header & ~(1ULL << 63));
    }

    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    uint64_t type = header & HEAP_TYPE_MASK;
    uint64_t alloc_size = get_object_alloc_size(type, payload_size);
    uint64_t total_object_size = alloc_size + 8;
    if (total_object_size > 256ULL * 1024 * 1024 || type > MAX_HEAP_TYPE) {
        fprintf(stderr, "\n[GC-DIAG] evacuate_value_local(tid=%d, bench=%s) corrupt header=0x%lx (type=%lu, payload=%lu) at old_hdr_ptr=%p (val=0x%lx, nursery=[%p..%p], free=%p)\n",
                self->thread_index, self->active_task_label,
                (unsigned long)header, (unsigned long)type, (unsigned long)payload_size, old_hdr_ptr, (unsigned long)val,
                self->nursery_start, self->nursery_end, self->nursery_free);
        _exit(1);
    }

    __atomic_fetch_add(&gc_stats_objects_promoted, 1, __ATOMIC_RELAXED);
    self->bytes_promoted_this_cycle += total_object_size;

    uint8_t* target_addr = immix_allocate_old_gen_local(self, total_object_size);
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
    gc_push_local_scan_worklist(self, target_addr);
    return new_val;
}

static inline __attribute__((always_inline)) intptr_t local_forward_slot_cb(void* ctx, intptr_t val, const char* desc, intptr_t* slot_ptr) {
    (void)desc;
    (void)slot_ptr;
    return evacuate_value_local((thread_t*)ctx, val);
}

static void gc_scan_single_object_local(thread_t* self, uint8_t* scan) {
    gc_scan_single_object_generic(scan, local_forward_slot_cb, NULL, self);
}

static void gc_drain_local_scan_worklist(thread_t* self) {
    while (self->local_scan_worklist_head < self->local_scan_worklist_count) {
        uint8_t* hdr_addr = self->local_scan_worklist[self->local_scan_worklist_head++];
        gc_scan_single_object_local(self, hdr_addr);
    }
    self->local_scan_worklist_head = 0;
    self->local_scan_worklist_count = 0;
}

static void trace_stack_for_thread_local(thread_t* t, void* rbp_val) {
    gc_trace_stack_for_thread_generic(t, rbp_val, local_forward_slot_cb, t);
}

static void wait_for_stw_gc_under_resume_mutex(thread_t* self) REQUIRES(resume_mutex) {
    void* rbp_val;
    void* rsp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    asm("movq %%rsp, %0" : "=r"(rsp_val));
    self->saved_rbp = rbp_val;
    self->saved_rsp = rsp_val;

    thread_state_t expected = THREAD_SUSPEND_PENDING;
    int need_ack = __atomic_compare_exchange_n(&self->state, &expected, THREAD_SUSPENDED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    if (!need_ack) {
        __atomic_store_n(&self->state, THREAD_SUSPENDED, __ATOMIC_SEQ_CST);
    }
    if (need_ack) {
        sem_post(&suspend_ack_sem);
    }

    while (self->state == THREAD_SUSPENDED) {
        scheme_rt_cond_wait(&resume_cond, &resume_mutex);
    }
    gc_pending = 0;
    refresh_nursery_registers(self);
    r15 = self->nursery_start;
    r14 = self->nursery_end_effective;
    self->last_seen_gc_cycle = gc_cycle_count;
}

static volatile uint64_t major_gc_epoch = 0;

static int begin_gc_session_ex(int is_major) {
    thread_t* self = current_thread_descriptor;
    if (self) {
        scheme_rt_mutex_lock(&resume_mutex);
        uint64_t start_major_epoch = __atomic_load_n(&major_gc_epoch, __ATOMIC_SEQ_CST);
        if (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
            while (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
                wait_for_stw_gc_under_resume_mutex(self);
            }
            if (!is_major || (__atomic_load_n(&major_gc_epoch, __ATOMIC_SEQ_CST) > start_major_epoch && !old_gen_resize_pending)) {
                scheme_rt_mutex_unlock(&resume_mutex);
                return 0;
            }
        }
        __atomic_store_n(&gc_in_progress, 1, __ATOMIC_SEQ_CST);
        while (active_local_minor_gcs > 0) {
            scheme_rt_cond_wait(&local_gc_done_cond, &resume_mutex);
        }
        scheme_rt_mutex_unlock(&resume_mutex);
    }
    return 1;
}

static int begin_gc_session(void) {
    return begin_gc_session_ex(0);
}

static void scheme_collect_garbage_stw(void) {
    if (!begin_gc_session()) {
        return;
    }
    suspend_all_threads();

    uint64_t total_nursery_size = gc_calculate_total_nursery_bytes();

    if (immix_get_available_bytes() < total_nursery_size * 2 || old_gen_resize_pending) {
        if (old_gen_resize_pending) {
            if (gc_verbose == 1) fprintf(stderr, "[GC] Escalating minor GC to Major GC to process old gen resize...\n");
        } else {
            if (gc_verbose == 1) fprintf(stderr, "[GC] Low Old Gen space. Running Major GC first...\n");
        }
        scheme_collect_garbage_major();
        if (immix_get_available_bytes() < total_nursery_size) {
            if (gc_verbose == 1) {
                fprintf(stderr, "[GC] Old Gen remaining space (%lu B) still smaller than nursery size (%lu B) after Major GC. Forcing immediate Old Gen resize...\n",
                        (unsigned long)immix_get_available_bytes(), (unsigned long)total_nursery_size);
            }
            old_gen_resize_pending = 1;
            scheme_collect_garbage_major();
            if (immix_get_available_bytes() < total_nursery_size) {
                fprintf(stderr, "Fatal Error: Out of memory (Old Gen space too small even after forced Major GC resizing to %lu B).\n", (unsigned long)old_gen_size);
                exit(1);
            }
        }
        resume_all_threads();
        if (current_thread_descriptor) {
            refresh_nursery_registers(current_thread_descriptor);
            r15 = current_thread_descriptor->nursery_start;
            r14 = current_thread_descriptor->nursery_end_effective;
            current_thread_descriptor->last_seen_gc_cycle = gc_cycle_count;
        }
        return;
    }
    scheme_collect_garbage_internal();
    resume_all_threads();
    if (current_thread_descriptor) {
        refresh_nursery_registers(current_thread_descriptor);
        r15 = current_thread_descriptor->nursery_start;
        r14 = current_thread_descriptor->nursery_end_effective;
        current_thread_descriptor->last_seen_gc_cycle = gc_cycle_count;
    }
}

void scheme_collect_garbage_local_with_roots(thread_t* self, intptr_t* extra_roots, int extra_root_count) {
    if (!self) self = current_thread_descriptor;
    if (!self || !self->initialized || !self->nursery_start) {
        scheme_collect_garbage_stw();
        return;
    }

    intptr_t* prev_extra_roots = self->local_gc_extra_roots;
    int prev_extra_count = self->local_gc_extra_root_count;
    if (extra_roots != NULL && extra_root_count > 0) {
        self->local_gc_extra_roots = extra_roots;
        self->local_gc_extra_root_count = extra_root_count;
    }

    scheme_rt_mutex_lock(&resume_mutex);
    if (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
        wait_for_stw_gc_under_resume_mutex(self);
        scheme_rt_mutex_unlock(&resume_mutex);
        self->local_gc_extra_roots = prev_extra_roots;
        self->local_gc_extra_root_count = prev_extra_count;
        return;
    }

    uint64_t self_nursery_sz = (uint64_t)(self->nursery_end - self->nursery_start);
    if (immix_get_available_bytes() < self_nursery_sz * 4 ||
        old_gen_resize_pending) {
        scheme_rt_mutex_unlock(&resume_mutex);
        scheme_collect_garbage_stw();
        self->local_gc_extra_roots = prev_extra_roots;
        self->local_gc_extra_root_count = prev_extra_count;
        return;
    }

    active_local_minor_gcs++;
    scheme_rt_mutex_unlock(&resume_mutex);

    struct timespec t_start, t_end;
    clock_gettime(CLOCK_MONOTONIC, &t_start);

    if (gc_poison == -1) gc_poison = getenv("SCHEME16_GC_POISON") ? 1 : 0;
    if (gc_verbose == -1) gc_verbose = getenv("SCHEME16_GC_VERBOSE") ? 1 : 0;

    uint64_t old_gen_used_before = old_gen_active_free >= old_gen_active_start
                                   ? (uint64_t)(old_gen_active_free - old_gen_active_start)
                                   : immix_total_allocated_bytes;
    uint64_t promoted_objs_before = __atomic_load_n(&gc_stats_objects_promoted, __ATOMIC_RELAXED);

    uint8_t* cur_free = (r15 >= self->nursery_start && r15 <= self->nursery_end) ? r15 : self->nursery_free;
    uint64_t used_before = (cur_free >= self->nursery_start && cur_free <= self->nursery_end)
                           ? (uint64_t)(cur_free - self->nursery_start) : 0;
    uint64_t cap_before = self_nursery_sz;
    self->bytes_promoted_this_cycle = 0;

    // 1. Forward explicit C extra roots
    if (self->extra_root_stack_depth > 0) {
        for (int lvl = 0; lvl < self->extra_root_stack_depth && lvl < 8; lvl++) {
            intptr_t* lvl_roots = self->extra_root_stack_ptrs[lvl];
            int lvl_count = self->extra_root_stack_counts[lvl];
            if (lvl_roots && lvl_count > 0) {
                for (int i = 0; i < lvl_count; i++) {
                    if (is_heap_ptr(lvl_roots[i])) {
                        lvl_roots[i] = evacuate_value_local(self, lvl_roots[i]);
                    }
                }
            }
        }
    } else if (prev_extra_roots && prev_extra_count > 0) {
        for (int i = 0; i < prev_extra_count; i++) {
            if (is_heap_ptr(prev_extra_roots[i])) {
                prev_extra_roots[i] = evacuate_value_local(self, prev_extra_roots[i]);
            }
        }
    }
    if (extra_roots != NULL && extra_root_count > 0) {
        for (int i = 0; i < extra_root_count; i++) {
            if (is_heap_ptr(extra_roots[i])) {
                extra_roots[i] = evacuate_value_local(self, extra_roots[i]);
            }
        }
    }

    // 2. Forward self's thread descriptor roots
    if (is_heap_ptr(self->exception_handler)) self->exception_handler = evacuate_value_local(self, self->exception_handler);
    if (is_heap_ptr(self->active_wind_handlers)) self->active_wind_handlers = evacuate_value_local(self, self->active_wind_handlers);
    if (is_heap_ptr(self->thunk)) self->thunk = evacuate_value_local(self, self->thunk);
    if (is_heap_ptr(self->result)) self->result = evacuate_value_local(self, self->result);
    if (self->active_syscall_buffer_ptr && *(self->active_syscall_buffer_ptr)) {
        intptr_t* root_ptr = *(self->active_syscall_buffer_ptr);
        if (is_heap_ptr(*root_ptr)) *root_ptr = evacuate_value_local(self, *root_ptr);
    }

    // 3. Walk self's Scheme call stack
    if (self->stack_bottom != NULL) {
        void* rbp_val;
        asm("movq %%rbp, %0" : "=r"(rbp_val));
        trace_stack_for_thread_local(self, rbp_val);
    }

    // 4. Scan self's per-thread remembered set (Old/Global -> Young_i slots)
    if (self->remembered_set_base && self->remembered_set_count_ptr) {
        intptr_t** rem_set = self->remembered_set_base;
        intptr_t rem_count = *(self->remembered_set_count_ptr);
        for (intptr_t i = 0; i < rem_count; i++) {
            intptr_t* slot_ptr = rem_set[i];
            intptr_t val = *slot_ptr;
            if (is_heap_ptr(val)) {
                uint8_t* ptr = (uint8_t*)UNTAG_HEAP_PTR(val);
                if (ptr >= self->nursery_start && ptr < self->nursery_end) {
                    *slot_ptr = evacuate_value_local(self, val);
                }
            }
        }
        *(self->remembered_set_count_ptr) = 0;
    }

    // 5. Scan global roots and dynamic JIT .so global roots for pointers into self's nursery
    extern intptr_t* scheme_global_roots[];
    intptr_t global_roots_count = (intptr_t)scheme_global_roots[0];
    for (intptr_t i = 1; i <= global_roots_count; i++) {
        intptr_t* root_ptr = scheme_global_roots[i];
        intptr_t val = *root_ptr;
        if (is_heap_ptr(val)) {
            uint8_t* ptr = (uint8_t*)UNTAG_HEAP_PTR(val);
            if (ptr >= self->nursery_start && ptr < self->nursery_end) {
                *root_ptr = evacuate_value_local(self, val);
            }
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
                uint8_t* ptr = (uint8_t*)UNTAG_HEAP_PTR(val);
                if (ptr >= self->nursery_start && ptr < self->nursery_end) {
                    *root_ptr = evacuate_value_local(self, val);
                }
            }
        }
    }

    gc_scan_ffi_roots_local(self);

    // 6. Drain self's transitive graph worklist
    gc_drain_local_scan_worklist(self);

    // 7. Reset self's nursery
    if (gc_poison == 1) {
        memset(self->nursery_start, 0x55, self->nursery_end - self->nursery_start);
    }
    self->nursery_free = self->nursery_start;

    // 8. Adaptive per-thread nursery sizing (only evaluated when nursery was >= 50% full)
    if (used_before >= (cap_before / 2)) {
        double percent_moved = cap_before > 0 ? ((double)self->bytes_promoted_this_cycle / cap_before) * 100.0 : 0.0;
        uint64_t max_allowed_nursery = 64ULL * 1024 * 1024;
        if (old_gen_size / 8 < max_allowed_nursery) {
            max_allowed_nursery = old_gen_size / 8;
        }
        if (percent_moved > 30.0 && cap_before * 2 <= max_allowed_nursery) {
            self->consecutive_high_promotions++;
            if (self->consecutive_high_promotions >= 2) {
                uint64_t new_nursery_size = cap_before * 2;
                uint8_t* new_ptr = (uint8_t*)malloc(new_nursery_size);
                if (new_ptr) {
                    scheme_rt_mutex_lock(&thread_table_mutex);
                    free(self->nursery_start);
                    self->nursery_start = new_ptr;
                    self->nursery_end = new_ptr + new_nursery_size;
                    self->nursery_free = new_ptr;
                    uint64_t margin = new_nursery_size / 8;
                    if (margin > 8 * 1024 * 1024) margin = 8 * 1024 * 1024;
                    self->nursery_end_effective = self->nursery_end - margin;
                    nursery_start = new_ptr;
                    nursery_end = self->nursery_end;
                    nursery_end_effective = self->nursery_end_effective;
                    scheme_rt_mutex_unlock(&thread_table_mutex);
                }
                self->consecutive_high_promotions = 0;
            }
        } else {
            self->consecutive_high_promotions = 0;
        }
    }

    refresh_nursery_registers(self);
    r15 = self->nursery_start;
    r14 = self->nursery_end_effective;

    clock_gettime(CLOCK_MONOTONIC, &t_end);
    double elapsed_ms = (t_end.tv_sec - t_start.tv_sec) * 1000.0 + (t_end.tv_nsec - t_start.tv_nsec) / 1000000.0;
    uint64_t my_cycle = __atomic_add_fetch(&gc_cycle_count, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(&gc_stats_minor_count, 1, __ATOMIC_RELAXED);

    if (gc_trace_fp) {
        double ts_start_ms = gc_trace_rel_ms(&t_start);
        double ts_end_ms = gc_trace_rel_ms(&t_end);
        uint64_t cap_after = (uint64_t)(self->nursery_end - self->nursery_start);
        uint64_t old_gen_used = old_gen_active_free >= old_gen_active_start
                                ? (uint64_t)(old_gen_active_free - old_gen_active_start)
                                : immix_total_allocated_bytes;
        uint64_t old_gen_total = (uint64_t)(old_gen_active_end - old_gen_active_start);
        uint64_t promoted_objs_delta = __atomic_load_n(&gc_stats_objects_promoted, __ATOMIC_RELAXED) - promoted_objs_before;
        char trig_bench[64], trig_phase[32];
        gc_trace_sanitize_str(trig_bench, sizeof(trig_bench), self->active_task_label);
        gc_trace_sanitize_str(trig_phase, sizeof(trig_phase), self->active_phase_label);

        uint64_t limit_b = immix_highest_used_block + 1;
        if (limit_b > immix_block_count) limit_b = immix_block_count;
        uint64_t free_blks = (immix_block_count > limit_b) ? (immix_block_count - limit_b) : 0;
        uint64_t rec_blks = 0;
        uint64_t full_blks = limit_b;

        pthread_mutex_lock(&gc_trace_mutex);
        gc_stats_minor_time_ms += elapsed_ms;
        if (elapsed_ms > gc_stats_minor_max_ms) gc_stats_minor_max_ms = elapsed_ms;
        if (gc_trace_fp) {
            fprintf(gc_trace_fp,
                    "{\"event\":\"gc\",\"cycle\":%lu,\"type\":\"LOCAL_MINOR\",\"ts_start_ms\":%.3f,\"ts_end_ms\":%.3f,\"pause_ms\":%.3f,"
                    "\"trigger_tid\":%d,\"trigger_bench\":\"%s\",\"trigger_phase\":\"%s\","
                    "\"dirty_cards\":0,\"objects_promoted\":%lu,\"objects_marked\":0,\"bytes_promoted_total\":%lu,"
                    "\"old_gen_before\":%lu,\"old_gen_after\":%lu,\"old_gen_cap\":%lu,"
                    "\"immix_blocks\":{\"free\":%lu,\"recyclable\":%lu,\"full\":%lu,\"highest_used\":%lu,\"total\":%lu},"
                    "\"threads\":[{\"tid\":%d,\"state\":%d,\"bench\":\"%s\",\"phase\":\"%s\","
                    "\"used_before\":%lu,\"cap_before\":%lu,\"cap_after\":%lu,\"promoted\":%lu}]}\n",
                    (unsigned long)my_cycle, ts_start_ms, ts_end_ms, elapsed_ms,
                    self->thread_index, trig_bench, trig_phase,
                    (unsigned long)promoted_objs_delta, (unsigned long)self->bytes_promoted_this_cycle,
                    (unsigned long)old_gen_used_before, (unsigned long)old_gen_used, (unsigned long)old_gen_total,
                    (unsigned long)free_blks, (unsigned long)rec_blks, (unsigned long)full_blks,
                    (unsigned long)immix_highest_used_block, (unsigned long)immix_block_count,
                    self->thread_index, (int)self->state, trig_bench, trig_phase,
                    (unsigned long)used_before, (unsigned long)cap_before, (unsigned long)cap_after,
                    (unsigned long)self->bytes_promoted_this_cycle);
        }
        pthread_mutex_unlock(&gc_trace_mutex);
    }

    scheme_rt_mutex_lock(&resume_mutex);
    active_local_minor_gcs--;
    if (active_local_minor_gcs == 0) {
        pthread_cond_broadcast(&local_gc_done_cond);
    }
    if (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
        wait_for_stw_gc_under_resume_mutex(self);
    }
    self->local_gc_extra_roots = prev_extra_roots;
    self->local_gc_extra_root_count = prev_extra_count;
    scheme_rt_mutex_unlock(&resume_mutex);
}

void scheme_collect_garbage_local(void) {
    scheme_collect_garbage_local_with_roots(current_thread_descriptor, NULL, 0);
}

void scheme_collect_garbage() {
    scheme_collect_garbage_local_with_roots(current_thread_descriptor, NULL, 0);
}

void scheme_collect_garbage_major(void) REQUIRES(thread_table_mutex) {
    gc_in_major_cycle = 1;

    uint64_t total_nursery_size = gc_calculate_total_nursery_bytes();

    if (!old_gen_resize_pending) {
        // 1. Run an in-place Immix mark-and-sweep cycle first!
        scheme_collect_garbage_internal();

        // 2. Only if available space AFTER sweeping dead objects is still < 2x nursery, trigger compacting resize
        if (immix_get_available_bytes() < total_nursery_size * 2) {
            old_gen_resize_pending = 1;
        }
    }

    if (old_gen_resize_pending) {
        uint64_t new_size = old_gen_size * 2;
        if (old_gen_max_size > 0 && new_size > old_gen_max_size) {
            new_size = old_gen_max_size;
        }
        if (new_size > old_gen_size) {
            void* aligned_new_space = NULL;
            if (posix_memalign(&aligned_new_space, IMMIX_BLOCK_SIZE, new_size) != 0) {
                aligned_new_space = NULL;
            }
            uint8_t* new_space = (uint8_t*)aligned_new_space;
            if (new_space) {
                uint64_t old_size = old_gen_size;
                uint8_t* prev_space = old_gen_active_start;
                old_gen_inactive_start = prev_space;
                old_gen_inactive_end = old_gen_active_end;

                old_gen_active_start = new_space;
                old_gen_active_end = new_space + new_size;
                old_gen_space1 = new_space;
                old_gen_size = new_size;

                gc_init_immix_heap(new_space, new_size);
                gc_reset_all_thread_tlabs();

                gc_in_compacting_resize = 1;
                scheme_collect_garbage_internal();
                gc_in_compacting_resize = 0;

                free(prev_space);
                old_gen_inactive_start = NULL;
                old_gen_inactive_end = NULL;

                if (gc_verbose == 1) {
                    char old_sz_str[32];
                    char new_sz_str[32];
                    format_bytes(old_sz_str, sizeof(old_sz_str), old_size);
                    format_bytes(new_sz_str, sizeof(new_sz_str), old_gen_size);
                    fprintf(stderr, "[GC] Immix Old Gen size doubled from %s to %s\n", old_sz_str, new_sz_str);
                }
            }
        }
        old_gen_resize_pending = 0;
    }

    __atomic_add_fetch(&major_gc_epoch, 1, __ATOMIC_SEQ_CST);
    gc_in_major_cycle = 0;
}

intptr_t scheme_collect_garbage_custom(intptr_t type, intptr_t debug_val) {
    static intptr_t sym_minor_cached = 0;
    intptr_t sym_minor = __atomic_load_n(&sym_minor_cached, __ATOMIC_RELAXED);
    if (__builtin_expect(sym_minor == 0, 0)) {
        sym_minor = get_symbol("minor");
        __atomic_store_n(&sym_minor_cached, sym_minor, __ATOMIC_RELAXED);
    }
    int is_major = (type != sym_minor && type != SCHEME_FALSE_VAL);
    int is_debug = (debug_val == SCHEME_TRUE_VAL);

    if (!begin_gc_session_ex(is_major)) {
        return SCHEME_VOID_VAL;
    }
    suspend_all_threads();

    if (is_debug) {
        fprintf(stderr, "[GC-DEBUG] Manual GC Triggered: Type=%s, Debug=True\n", is_major ? "MAJOR" : "MINOR");
        uint64_t nursery_size = nursery_end - nursery_start;
        uint64_t nursery_used = r15 - nursery_start;
        uint64_t old_gen_used = old_gen_active_free - old_gen_active_start;
        uint64_t old_gen_total = old_gen_active_end - old_gen_active_start;
        fprintf(stderr, "[GC-DEBUG] Before GC: Nursery Used: %lu/%lu B, Old Gen Used: %lu/%lu B\n", 
                (unsigned long)nursery_used, (unsigned long)nursery_size, (unsigned long)old_gen_used, (unsigned long)old_gen_total);
    }

    int old_gc_validate = gc_validate;
    int old_gc_verbose = gc_verbose;
    if (is_debug) {
        gc_validate = 1;
        gc_verbose = 1;
    }

    if (is_major) {
        scheme_collect_garbage_major();
    } else {
        uint64_t nursery_size = nursery_end - nursery_start;
        if (immix_get_available_bytes() < nursery_size) {
            if (is_debug) {
                fprintf(stderr, "[GC-DEBUG] Low Old Gen space. Escalating minor GC to Major GC...\n");
            }
            scheme_collect_garbage_major();
        } else {
            scheme_collect_garbage_internal();
        }
    }

    r15 = nursery_start;
    r14 = nursery_end_effective;

    gc_validate = old_gc_validate;
    gc_verbose = old_gc_verbose;

    if (is_debug) {
        uint64_t nursery_size = nursery_end - nursery_start;
        uint64_t nursery_used = r15 - nursery_start;
        uint64_t old_gen_used = old_gen_active_free - old_gen_active_start;
        uint64_t old_gen_total = old_gen_active_end - old_gen_active_start;
        fprintf(stderr, "[GC-DEBUG] After GC: Nursery Used: %lu/%lu B, Old Gen Used: %lu/%lu B\n", 
                (unsigned long)nursery_used, (unsigned long)nursery_size, (unsigned long)old_gen_used, (unsigned long)old_gen_total);
    }
    resume_all_threads();
    return SCHEME_VOID_VAL;
}

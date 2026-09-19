// GC Telemetry & JSONL Event Tracer

static double gc_trace_rel_ms(const struct timespec* ts) {
    return (ts->tv_sec - gc_trace_epoch_ts.tv_sec) * 1000.0 +
           (ts->tv_nsec - gc_trace_epoch_ts.tv_nsec) / 1000000.0;
}

static void gc_trace_sanitize_str(char* dst, size_t cap, const char* src) {
    if (!src || cap == 0) {
        if (cap > 0) dst[0] = '\0';
        return;
    }
    size_t j = 0;
    for (size_t i = 0; src[i] != '\0' && j + 1 < cap; i++) {
        char c = src[i];
        if (c == '"' || c == '\\' || c < 32 || c > 126) {
            dst[j++] = '_';
        } else {
            dst[j++] = c;
        }
    }
    dst[j] = '\0';
}

static void* gc_trace_sampler_loop(void* arg) {
    (void)arg;
    struct timespec sleep_ts;
    sleep_ts.tv_sec = gc_trace_sample_interval_ms / 1000;
    sleep_ts.tv_nsec = (gc_trace_sample_interval_ms % 1000) * 1000000L;

    while (__atomic_load_n(&gc_trace_sampler_running, __ATOMIC_ACQUIRE)) {
        nanosleep(&sleep_ts, NULL);
        if (!__atomic_load_n(&gc_trace_sampler_running, __ATOMIC_ACQUIRE)) break;
        if (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) continue;

        scheme_rt_mutex_lock(&thread_table_mutex);
        if (!__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST) && gc_trace_fp) {
            struct timespec now;
            clock_gettime(CLOCK_MONOTONIC, &now);
            double ts_ms = gc_trace_rel_ms(&now);

            pthread_mutex_lock(&gc_trace_mutex);
            if (gc_trace_fp) {
                uint64_t og_used = old_gen_active_free >= old_gen_active_start ? (uint64_t)(old_gen_active_free - old_gen_active_start) : immix_total_allocated_bytes;
                fprintf(gc_trace_fp, "{\"event\":\"sample\",\"ts_ms\":%.3f,\"old_gen_used\":%lu,\"old_gen_cap\":%lu,\"highest_block\":%lu,\"threads\":[",
                        ts_ms, (unsigned long)og_used, (unsigned long)old_gen_size, (unsigned long)immix_highest_used_block);
                int first = 1;
                for (int i = 0; i < active_thread_count; i++) {
                    thread_t* t = active_threads[i];
                    if (!t || !t->initialized || !t->nursery_start) continue;
                    uint64_t cap = (uint64_t)(t->nursery_end - t->nursery_start);
                    uint64_t used = (t->nursery_free >= t->nursery_start && t->nursery_free <= t->nursery_end)
                                    ? (uint64_t)(t->nursery_free - t->nursery_start) : 0;
                    char task_buf[64], phase_buf[32];
                    gc_trace_sanitize_str(task_buf, sizeof(task_buf), t->active_task_label);
                    gc_trace_sanitize_str(phase_buf, sizeof(phase_buf), t->active_phase_label);
                    fprintf(gc_trace_fp, "%s{\"tid\":%d,\"state\":%d,\"bench\":\"%s\",\"phase\":\"%s\",\"used\":%lu,\"cap\":%lu}",
                            first ? "" : ",", t->thread_index, (int)t->state, task_buf, phase_buf,
                            (unsigned long)used, (unsigned long)cap);
                    first = 0;
                }
                fprintf(gc_trace_fp, "]}\n");
            }
            pthread_mutex_unlock(&gc_trace_mutex);
        }
        scheme_rt_mutex_unlock(&thread_table_mutex);
    }
    return NULL;
}

void gc_trace_init(void) {
    const char* path = getenv("SCHEME16_GC_TRACE");
    if (!path || path[0] == '\0') return;

    const char* sample_env = getenv("SCHEME16_GC_TRACE_SAMPLE_MS");
    if (sample_env) {
        gc_trace_sample_interval_ms = atoi(sample_env);
    }

    clock_gettime(CLOCK_MONOTONIC, &gc_trace_epoch_ts);
    gc_trace_fp = fopen(path, "w");
    if (!gc_trace_fp) {
        fprintf(stderr, "[GC-TRACE] Warning: could not open trace file %s\n", path);
        return;
    }

    uint64_t main_nursery_sz = main_thread.nursery_end - main_thread.nursery_start;
    fprintf(gc_trace_fp,
            "{\"event\":\"init\",\"ts_ms\":0.000,\"old_gen_size\":%lu,\"old_gen_max_size\":%lu,\"nursery_size\":%lu,\"immix_block_size\":%lu,\"immix_block_count\":%lu}\n",
            (unsigned long)old_gen_size, (unsigned long)old_gen_max_size,
            (unsigned long)main_nursery_sz, (unsigned long)IMMIX_BLOCK_SIZE, (unsigned long)immix_block_count);
    fflush(gc_trace_fp);

    if (gc_trace_sample_interval_ms > 0) {
        __atomic_store_n(&gc_trace_sampler_running, 1, __ATOMIC_RELEASE);
        pthread_create(&gc_trace_sampler_pthread, NULL, gc_trace_sampler_loop, NULL);
    }
}

void gc_trace_shutdown(void) {
    if (!gc_trace_fp) return;
    if (__atomic_load_n(&gc_trace_sampler_running, __ATOMIC_ACQUIRE)) {
        __atomic_store_n(&gc_trace_sampler_running, 0, __ATOMIC_RELEASE);
        pthread_join(gc_trace_sampler_pthread, NULL);
    }
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    pthread_mutex_lock(&gc_trace_mutex);
    if (gc_trace_fp) {
        fprintf(gc_trace_fp, "{\"event\":\"shutdown\",\"ts_ms\":%.3f,\"minor_count\":%lu,\"major_count\":%lu,\"minor_time_ms\":%.3f,\"major_time_ms\":%.3f}\n",
                gc_trace_rel_ms(&now), (unsigned long)gc_stats_minor_count, (unsigned long)gc_stats_major_count,
                gc_stats_minor_time_ms, gc_stats_major_time_ms);
        fflush(gc_trace_fp);
        fclose(gc_trace_fp);
        gc_trace_fp = NULL;
    }
    pthread_mutex_unlock(&gc_trace_mutex);
}

intptr_t scheme_gc_trace_phase(intptr_t worker_id_val, intptr_t bench_str_val, intptr_t phase_str_val) {
    thread_t* self = current_thread_descriptor;
    if (!self) return SCHEME_VOID_VAL;

    int wid = ((worker_id_val & FIXNUM_MASK) == FIXNUM_TAG) ? (int)UNTAG_FIXNUM(worker_id_val) : self->thread_index;
    const char* bench_cstr = is_heap_ptr(bench_str_val) ? (const char*)UNTAG_HEAP_PTR(bench_str_val) : "unknown";
    const char* phase_cstr = is_heap_ptr(phase_str_val) ? (const char*)UNTAG_HEAP_PTR(phase_str_val) : "unknown";

    scheme_rt_mutex_lock(&thread_table_mutex);
    if (wid > 0) {
        self->thread_index = wid;
    }
    gc_trace_sanitize_str(self->active_task_label, sizeof(self->active_task_label), bench_cstr);
    gc_trace_sanitize_str(self->active_phase_label, sizeof(self->active_phase_label), phase_cstr);

    if (gc_trace_fp) {
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        double ts_ms = gc_trace_rel_ms(&now);
        uint64_t cap = (self->nursery_start && self->nursery_end) ? (uint64_t)(self->nursery_end - self->nursery_start) : 0;
        uint64_t used = (self->nursery_start && self->nursery_free >= self->nursery_start && self->nursery_free <= self->nursery_end)
                        ? (uint64_t)(self->nursery_free - self->nursery_start) : 0;
        uint64_t og_used = old_gen_active_free >= old_gen_active_start ? (uint64_t)(old_gen_active_free - old_gen_active_start) : immix_total_allocated_bytes;

        pthread_mutex_lock(&gc_trace_mutex);
        if (gc_trace_fp) {
            fprintf(gc_trace_fp,
                    "{\"event\":\"phase\",\"ts_ms\":%.3f,\"tid\":%d,\"bench\":\"%s\",\"phase\":\"%s\",\"nursery_used\":%lu,\"nursery_cap\":%lu,\"old_gen_used\":%lu,\"old_gen_cap\":%lu}\n",
                    ts_ms, self->thread_index, self->active_task_label, self->active_phase_label,
                    (unsigned long)used, (unsigned long)cap, (unsigned long)og_used, (unsigned long)old_gen_size);
            fflush(gc_trace_fp);
        }
        pthread_mutex_unlock(&gc_trace_mutex);
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
    return SCHEME_VOID_VAL;
}


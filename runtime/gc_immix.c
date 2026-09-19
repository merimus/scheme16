// Immix Block/Line Allocator, Nursery Pool, and Sweeping

static void gc_push_scan_worklist(uint8_t* hdr_addr) {
    if (gc_scan_worklist_count >= gc_scan_worklist_cap) {
        uint64_t new_cap = gc_scan_worklist_cap == 0 ? 65536 : gc_scan_worklist_cap * 2;
        uint8_t** new_list = (uint8_t**)realloc(gc_scan_worklist, new_cap * sizeof(uint8_t*));
        if (!new_list) {
            fprintf(stderr, "Fatal: Out of memory growing GC scan worklist\n");
            exit(1);
        }
        gc_scan_worklist = new_list;
        gc_scan_worklist_cap = new_cap;
    }
    gc_scan_worklist[gc_scan_worklist_count++] = hdr_addr;
}

static pthread_mutex_t immix_alloc_mutex = PTHREAD_MUTEX_INITIALIZER;
static int active_local_minor_gcs = 0;
static pthread_cond_t local_gc_done_cond = PTHREAD_COND_INITIALIZER;

static void gc_reset_all_thread_tlabs(void) REQUIRES(thread_table_mutex) {
    main_thread.immix_local_block = 0;
    main_thread.immix_local_cursor = NULL;
    main_thread.immix_local_limit = NULL;
    main_thread.immix_local_overflow_block = 0;
    main_thread.immix_local_overflow_cursor = NULL;
    main_thread.immix_local_overflow_limit = NULL;
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t) {
            t->immix_local_block = 0;
            t->immix_local_cursor = NULL;
            t->immix_local_limit = NULL;
            t->immix_local_overflow_block = 0;
            t->immix_local_overflow_cursor = NULL;
            t->immix_local_overflow_limit = NULL;
        }
    }
}

void gc_init_immix_heap(uint8_t* start, uint64_t size_bytes) {
    gc_card_table_size = (size_bytes + GC_CARD_SIZE - 1) >> GC_CARD_SHIFT;
    immix_block_count = (size_bytes + IMMIX_BLOCK_SIZE - 1) >> IMMIX_BLOCK_SHIFT;

    if (gc_card_table) free(gc_card_table);
    if (gc_obj_start_bitmap) free(gc_obj_start_bitmap);
    if (gc_mark_bitmap) free(gc_mark_bitmap);
    if (immix_blocks) free(immix_blocks);

    gc_card_table = (uint8_t*)calloc(gc_card_table_size, 1);
    gc_obj_start_bitmap = (uint64_t*)calloc(gc_card_table_size, sizeof(uint64_t));
    gc_mark_bitmap = (uint64_t*)calloc(gc_card_table_size, sizeof(uint64_t));
    immix_blocks = (immix_block_t*)calloc(immix_block_count, sizeof(immix_block_t));

    if (!gc_card_table || !gc_obj_start_bitmap || !gc_mark_bitmap || !immix_blocks) {
        fprintf(stderr, "Fatal: Out of memory allocating Immix GC metadata tables\n");
        exit(1);
    }

    gc_card_table_biased = gc_card_table - ((uintptr_t)start >> GC_CARD_SHIFT);
    immix_current_block = 0;
    immix_highest_used_block = 0;
    immix_cursor = NULL;
    immix_limit = NULL;
    immix_total_allocated_bytes = 0;
    main_thread.immix_local_block = 0;
    main_thread.immix_local_cursor = NULL;
    main_thread.immix_local_limit = NULL;
    main_thread.immix_local_overflow_block = 0;
    main_thread.immix_local_overflow_cursor = NULL;
    main_thread.immix_local_overflow_limit = NULL;
}

void gc_free_immix_metadata(void) {
    if (gc_card_table) { free(gc_card_table); gc_card_table = NULL; }
    if (gc_obj_start_bitmap) { free(gc_obj_start_bitmap); gc_obj_start_bitmap = NULL; }
    if (gc_mark_bitmap) { free(gc_mark_bitmap); gc_mark_bitmap = NULL; }
    if (immix_blocks) { free(immix_blocks); immix_blocks = NULL; }
    if (gc_scan_worklist) { free(gc_scan_worklist); gc_scan_worklist = NULL; gc_scan_worklist_cap = 0; }
    if (main_thread.local_scan_worklist) {
        free(main_thread.local_scan_worklist);
        main_thread.local_scan_worklist = NULL;
        main_thread.local_scan_worklist_cap = 0;
    }
}

void gc_mark_card(void* slot) {
    thread_t* self = current_thread_descriptor;
    if (self && self->nursery_start && slot) {
        intptr_t val = *(intptr_t*)slot;
        if ((val & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
            uint8_t* ptr = (uint8_t*)UNTAG_HEAP_PTR(val);
            if (ptr >= self->nursery_start && ptr < self->nursery_end &&
                ((uint8_t*)slot < self->nursery_start || (uint8_t*)slot >= self->nursery_end)) {
                if (self->remembered_set_base && self->remembered_set_count_ptr &&
                    *(self->remembered_set_count_ptr) < remembered_set_capacity) {
                    self->remembered_set_base[(*(self->remembered_set_count_ptr))++] = (intptr_t*)slot;
                }
            }
        }
    }
    if ((uint8_t*)slot >= old_gen_active_start && (uint8_t*)slot < old_gen_active_end) {
        gc_card_table_biased[(uintptr_t)slot >> GC_CARD_SHIFT] = 1;
    }
}

void gc_record_object_start(uint8_t* hdr_addr) {
    if (hdr_addr >= old_gen_active_start && hdr_addr < old_gen_active_end) {
        uintptr_t off = hdr_addr - old_gen_active_start;
        uint64_t card_idx = off >> GC_CARD_SHIFT;
        uint64_t bit_idx = (off >> 3) & 63;
        __atomic_fetch_or(&gc_obj_start_bitmap[card_idx], (1ULL << bit_idx), __ATOMIC_RELAXED);
    }
}

static inline void immix_mark_lines_occupied(uint8_t* hdr_addr, uint64_t total_object_size) {
    uintptr_t start_off = hdr_addr - old_gen_active_start;
    uintptr_t end_off = start_off + total_object_size - 1;
    uint64_t start_line_global = start_off >> GC_LINE_SHIFT;
    uint64_t end_line_global = end_off >> GC_LINE_SHIFT;
    uint64_t b = start_line_global >> 7;
    uint64_t l = start_line_global & 127;
    if (b < immix_block_count) {
        if (b > immix_highest_used_block) {
            immix_highest_used_block = b;
        }
        if (immix_blocks[b].line_marks[l] == 0) {
            immix_blocks[b].line_marks[l] = 1;
            immix_blocks[b].marked_line_count++;
        }
    }
    if (__builtin_expect(start_line_global != end_line_global, 0)) {
        for (uint64_t g = start_line_global + 1; g <= end_line_global; g++) {
            uint64_t gb = g >> 7;
            uint64_t gl = g & 127;
            if (gb < immix_block_count) {
                if (gb > immix_highest_used_block) {
                    immix_highest_used_block = gb;
                }
                if (immix_blocks[gb].line_marks[gl] == 0) {
                    immix_blocks[gb].line_marks[gl] = 1;
                    immix_blocks[gb].marked_line_count++;
                }
            }
        }
    }
}

static inline void immix_mark_lines_for_major_gc(uint8_t* hdr_addr, uint64_t total_object_size) {
    uintptr_t start_off = hdr_addr - old_gen_active_start;
    uintptr_t end_off = start_off + total_object_size - 1;
    uint64_t start_line_global = start_off >> GC_LINE_SHIFT;
    uint64_t end_line_global = end_off >> GC_LINE_SHIFT;
    uint64_t b = start_line_global >> 7;
    uint64_t l = start_line_global & 127;
    if (b < immix_block_count) {
        immix_blocks[b].mark_line_marks[l] = 1;
    }
    if (__builtin_expect(start_line_global != end_line_global, 0)) {
        for (uint64_t g = start_line_global + 1; g <= end_line_global; g++) {
            uint64_t gb = g >> 7;
            uint64_t gl = g & 127;
            if (gb < immix_block_count) {
                immix_blocks[gb].mark_line_marks[gl] = 1;
            }
        }
    }
}

intptr_t scheme_collect_garbage_custom(intptr_t type, intptr_t debug_val);

static uint8_t* immix_allocate_old_gen_internal(thread_t* self, uint64_t total_object_size, int from_mutator) {
    total_object_size = (total_object_size + 7) & ~7;
    if (!self) self = &main_thread;

    // 1. Fast path: lock-free bump allocate inside thread-local primary hole/block cursor
    if (__builtin_expect(self->immix_local_cursor != NULL &&
                         self->immix_local_cursor + total_object_size <= self->immix_local_limit, 1)) {
        uint8_t* res = self->immix_local_cursor;
        self->immix_local_cursor += total_object_size;
        *(uint64_t*)res = MAKE_HEADER(total_object_size - 8, TYPE_BYTEVECTOR, 0);
        uintptr_t off = res - old_gen_active_start;
        __atomic_fetch_or(&gc_obj_start_bitmap[off >> GC_CARD_SHIFT], (1ULL << ((off >> 3) & 63)), __ATOMIC_RELEASE);
        uint64_t new_tot = __atomic_add_fetch(&immix_total_allocated_bytes, total_object_size, __ATOMIC_RELAXED);
        old_gen_active_free = old_gen_active_start + new_tot;
        return res;
    }

    // 1b. Medium-object overflow buffer fast path
    if (total_object_size <= IMMIX_BLOCK_SIZE &&
        self->immix_local_overflow_cursor != NULL &&
        self->immix_local_overflow_cursor + total_object_size <= self->immix_local_overflow_limit) {
        uint8_t* res = self->immix_local_overflow_cursor;
        self->immix_local_overflow_cursor += total_object_size;
        *(uint64_t*)res = MAKE_HEADER(total_object_size - 8, TYPE_BYTEVECTOR, 0);
        uintptr_t off = res - old_gen_active_start;
        __atomic_fetch_or(&gc_obj_start_bitmap[off >> GC_CARD_SHIFT], (1ULL << ((off >> 3) & 63)), __ATOMIC_RELEASE);
        uint64_t new_tot = __atomic_add_fetch(&immix_total_allocated_bytes, total_object_size, __ATOMIC_RELAXED);
        old_gen_active_free = old_gen_active_start + new_tot;
        return res;
    }

    for (int gc_retry = 0; gc_retry < 3; gc_retry++) {
        pthread_mutex_lock(&immix_alloc_mutex);

        // 2. Slow path for objects <= 32KB: claim next recyclable hole or free block for this thread
        if (total_object_size <= IMMIX_BLOCK_SIZE) {
            for (int pass = 0; pass < 2; pass++) {
                uint64_t start_b = (pass == 0) ? immix_current_block : 0;
                uint64_t end_b = (pass == 0) ? immix_block_count : immix_current_block;
                for (uint64_t b = start_b; b < end_b; b++) {
                    if (immix_blocks[b].state == IMMIX_BLOCK_FREE) {
                        immix_blocks[b].state = IMMIX_BLOCK_FULL;
                        immix_blocks[b].next_hole_line = IMMIX_LINES_PER_BLOCK;
                        memset(immix_blocks[b].line_marks, 1, IMMIX_LINES_PER_BLOCK);
                        immix_blocks[b].marked_line_count = IMMIX_LINES_PER_BLOCK;
                        if (b > immix_highest_used_block) immix_highest_used_block = b;
                        immix_current_block = b + 1;
                        if (immix_current_block >= immix_block_count) immix_current_block = 0;

                        uint8_t* blk_start = old_gen_active_start + (b << IMMIX_BLOCK_SHIFT);
                        uint8_t* res = blk_start;
                        if (self->immix_local_cursor != NULL &&
                            (uint64_t)(self->immix_local_limit - self->immix_local_cursor) >= GC_LINE_SIZE &&
                            total_object_size > GC_LINE_SIZE) {
                            self->immix_local_overflow_block = b;
                            self->immix_local_overflow_cursor = blk_start + total_object_size;
                            self->immix_local_overflow_limit = blk_start + IMMIX_BLOCK_SIZE;
                        } else {
                            self->immix_local_block = b;
                            self->immix_local_cursor = blk_start + total_object_size;
                            self->immix_local_limit = blk_start + IMMIX_BLOCK_SIZE;
                        }
                        *(uint64_t*)res = MAKE_HEADER(total_object_size - 8, TYPE_BYTEVECTOR, 0);
                        uintptr_t off = res - old_gen_active_start;
                        __atomic_fetch_or(&gc_obj_start_bitmap[off >> GC_CARD_SHIFT], (1ULL << ((off >> 3) & 63)), __ATOMIC_RELEASE);
                        uint64_t new_tot = __atomic_add_fetch(&immix_total_allocated_bytes, total_object_size, __ATOMIC_RELAXED);
                        old_gen_active_free = old_gen_active_start + new_tot;
                        pthread_mutex_unlock(&immix_alloc_mutex);
                        return res;
                    } else if (immix_blocks[b].state == IMMIX_BLOCK_RECYCLABLE) {
                        uint16_t l = immix_blocks[b].next_hole_line;
                        while (l < IMMIX_LINES_PER_BLOCK) {
                            while (l < IMMIX_LINES_PER_BLOCK && immix_blocks[b].line_marks[l] != 0) {
                                l++;
                            }
                            if (l >= IMMIX_LINES_PER_BLOCK) break;
                            uint16_t hole_start = l;
                            while (l < IMMIX_LINES_PER_BLOCK && immix_blocks[b].line_marks[l] == 0) {
                                l++;
                            }
                            uint16_t hole_lines = l - hole_start;
                            uint64_t hole_bytes = (uint64_t)hole_lines << GC_LINE_SHIFT;
                            if (hole_bytes >= total_object_size) {
                                immix_current_block = b;
                                immix_blocks[b].next_hole_line = l;
                                if (l >= IMMIX_LINES_PER_BLOCK) {
                                    immix_blocks[b].state = IMMIX_BLOCK_FULL;
                                }
                                memset(&immix_blocks[b].line_marks[hole_start], 1, hole_lines);
                                immix_blocks[b].marked_line_count += hole_lines;
                                if (b > immix_highest_used_block) immix_highest_used_block = b;
                                uint8_t* hole_ptr = old_gen_active_start + (b << IMMIX_BLOCK_SHIFT) + ((uint64_t)hole_start << GC_LINE_SHIFT);
                                self->immix_local_block = b;
                                self->immix_local_cursor = hole_ptr + total_object_size;
                                self->immix_local_limit = hole_ptr + hole_bytes;
                                uint8_t* res = hole_ptr;
                                *(uint64_t*)res = MAKE_HEADER(total_object_size - 8, TYPE_BYTEVECTOR, 0);
                                uintptr_t off = res - old_gen_active_start;
                                __atomic_fetch_or(&gc_obj_start_bitmap[off >> GC_CARD_SHIFT], (1ULL << ((off >> 3) & 63)), __ATOMIC_RELEASE);
                                uint64_t new_tot = __atomic_add_fetch(&immix_total_allocated_bytes, total_object_size, __ATOMIC_RELAXED);
                                old_gen_active_free = old_gen_active_start + new_tot;
                                pthread_mutex_unlock(&immix_alloc_mutex);
                                return res;
                            }
                        }
                        immix_blocks[b].next_hole_line = l;
                        if (l >= IMMIX_LINES_PER_BLOCK) {
                            immix_blocks[b].state = IMMIX_BLOCK_FULL;
                        }
                    }
                }
            }
        } else {
            // 3. Large object (> 32KB): find contiguous free blocks
            uint64_t blocks_needed = (total_object_size + IMMIX_BLOCK_SIZE - 1) >> IMMIX_BLOCK_SHIFT;
            for (uint64_t b = 0; b + blocks_needed <= immix_block_count; b++) {
                int all_free = 1;
                for (uint64_t k = 0; k < blocks_needed; k++) {
                    if (immix_blocks[b + k].state != IMMIX_BLOCK_FREE) {
                        all_free = 0;
                        b += k;
                        break;
                    }
                }
                if (all_free) {
                    for (uint64_t k = 0; k < blocks_needed; k++) {
                        immix_blocks[b + k].state = IMMIX_BLOCK_FULL;
                    }
                    if (b + blocks_needed - 1 > immix_highest_used_block) {
                        immix_highest_used_block = b + blocks_needed - 1;
                    }
                    uint8_t* res = old_gen_active_start + (b << IMMIX_BLOCK_SHIFT);
                    *(uint64_t*)res = MAKE_HEADER(total_object_size - 8, TYPE_BYTEVECTOR, 0);
                    immix_mark_lines_occupied(res, total_object_size);
                    gc_record_object_start(res);
                    uint64_t new_tot = __atomic_add_fetch(&immix_total_allocated_bytes, total_object_size, __ATOMIC_RELAXED);
                    old_gen_active_free = old_gen_active_start + new_tot;
                    pthread_mutex_unlock(&immix_alloc_mutex);
                    return res;
                }
            }
        }

        pthread_mutex_unlock(&immix_alloc_mutex);
        if (!from_mutator || gc_retry == 2) {
            break;
        }
        if (gc_retry == 1) {
            old_gen_resize_pending = 1;
        }
        scheme_collect_garbage_custom(0, SCHEME_FALSE_VAL);
    }

    fprintf(stderr, "Fatal Error: Out of memory in Immix Old Gen allocator (Needed %lu bytes)\n",
            (unsigned long)total_object_size);
    exit(1);
}

uint8_t* immix_allocate_old_gen_local(thread_t* self, uint64_t total_object_size) {
    return immix_allocate_old_gen_internal(self, total_object_size, 0);
}

uint8_t* immix_allocate_old_gen(uint64_t total_object_size) {
    return immix_allocate_old_gen_internal(current_thread_descriptor ? current_thread_descriptor : &main_thread, total_object_size, 0);
}

uint8_t* immix_allocate_old_gen_mutator(uint64_t total_object_size) {
    return immix_allocate_old_gen_internal(current_thread_descriptor ? current_thread_descriptor : &main_thread, total_object_size, 1);
}

static uint64_t immix_get_available_bytes(void) {
    uint64_t avail = (immix_cursor && immix_limit > immix_cursor) ? (uint64_t)(immix_limit - immix_cursor) : 0;
    uint64_t limit_b = immix_highest_used_block + 1;
    if (limit_b > immix_block_count) limit_b = immix_block_count;
    for (uint64_t b = 0; b < limit_b; b++) {
        if (immix_blocks[b].state == IMMIX_BLOCK_FREE) {
            avail += IMMIX_BLOCK_SIZE;
        } else if (immix_blocks[b].state == IMMIX_BLOCK_RECYCLABLE) {
            avail += (uint64_t)(IMMIX_LINES_PER_BLOCK - immix_blocks[b].marked_line_count) * GC_LINE_SIZE;
        }
    }
    if (limit_b < immix_block_count) {
        avail += (immix_block_count - limit_b) * IMMIX_BLOCK_SIZE;
    }
    return avail;
}

void gc_print_stats_summary(void) {
    if (gc_stats_enabled == -1) {
        gc_stats_enabled = getenv("SCHEME16_GC_STATS") ? 1 : 0;
    }
    if (!gc_stats_enabled) return;

    double avg_minor = gc_stats_minor_count > 0 ? (gc_stats_minor_time_ms / gc_stats_minor_count) : 0.0;
    double avg_major = gc_stats_major_count > 0 ? (gc_stats_major_time_ms / gc_stats_major_count) : 0.0;

    fprintf(stderr, "\n=========================================================\n");
    fprintf(stderr, "         Scheme16 Immix GC & Card Table Telemetry        \n");
    fprintf(stderr, "=========================================================\n");
    fprintf(stderr, "Minor GCs:                       %lu (Total: %.2f ms, Avg: %.2f ms, Max: %.2f ms)\n",
            (unsigned long)gc_stats_minor_count, gc_stats_minor_time_ms, avg_minor, gc_stats_minor_max_ms);
    fprintf(stderr, "Major GCs (Immix Mark-Region):   %lu (Total: %.2f ms, Avg: %.2f ms, Max: %.2f ms)\n",
            (unsigned long)gc_stats_major_count, gc_stats_major_time_ms, avg_major, gc_stats_major_max_ms);
    fprintf(stderr, "Dirty Cards Scanned:             %lu\n", (unsigned long)gc_stats_dirty_cards_scanned);
    fprintf(stderr, "Nursery Objects Promoted:        %lu\n", (unsigned long)gc_stats_objects_promoted);
    fprintf(stderr, "Old-Gen Objects Marked In-Place: %lu\n", (unsigned long)gc_stats_objects_marked_in_place);
    fprintf(stderr, "Old-Gen Heap Capacity:           %lu MB (Single Immix Space)\n", (unsigned long)(old_gen_size / (1024 * 1024)));
    fprintf(stderr, "=========================================================\n");
}

void scheme_remembered_set_overflow(intptr_t* slot) {
    gc_mark_card(slot);
}

#define MAX_RETIRED_NURSERIES 256
#define MAX_POOLED_NURSERIES 32

typedef struct {
    uint8_t* start;
    uint8_t* end;
} nursery_region_t;

static nursery_region_t retired_nurseries[MAX_RETIRED_NURSERIES] GUARDED_BY(thread_table_mutex);
static int retired_nursery_count GUARDED_BY(thread_table_mutex) = 0;

static nursery_region_t pooled_nurseries[MAX_POOLED_NURSERIES] GUARDED_BY(thread_table_mutex);
static int pooled_nursery_count GUARDED_BY(thread_table_mutex) = 0;

uint8_t* gc_acquire_nursery_buffer(uint64_t size) {
    scheme_rt_mutex_lock(&thread_table_mutex);
    for (int i = pooled_nursery_count - 1; i >= 0; i--) {
        uint64_t buf_sz = (uint64_t)(pooled_nurseries[i].end - pooled_nurseries[i].start);
        if (buf_sz == size) {
            uint8_t* buf = pooled_nurseries[i].start;
            pooled_nurseries[i] = pooled_nurseries[pooled_nursery_count - 1];
            pooled_nursery_count--;
            scheme_rt_mutex_unlock(&thread_table_mutex);
            return buf;
        }
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
    return (uint8_t*)malloc(size);
}

void gc_retire_thread_nursery(thread_t* t) {
    if (!t || !t->nursery_start) return;
    if (t->nursery_free > t->nursery_start) {
        scheme_rt_mutex_lock(&thread_table_mutex);
        int full = (retired_nursery_count >= MAX_RETIRED_NURSERIES);
        scheme_rt_mutex_unlock(&thread_table_mutex);
        if (full) {
            scheme_collect_garbage();
        }
    }
    scheme_rt_mutex_lock(&thread_table_mutex);
    uint8_t* start = t->nursery_start;
    uint8_t* end = t->nursery_end;
    uint8_t* free_ptr = t->nursery_free;
    t->nursery_start = NULL;
    if (free_ptr <= start) {
        if (pooled_nursery_count < MAX_POOLED_NURSERIES) {
            pooled_nurseries[pooled_nursery_count].start = start;
            pooled_nurseries[pooled_nursery_count].end = end;
            pooled_nursery_count++;
        } else {
            free(start);
        }
    } else if (retired_nursery_count < MAX_RETIRED_NURSERIES) {
        retired_nurseries[retired_nursery_count].start = start;
        retired_nurseries[retired_nursery_count].end = end;
        retired_nursery_count++;
    } else {
        free(start);
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
}


static void immix_sweep_after_major_gc(void) REQUIRES(thread_table_mutex) {
    uint64_t limit_b = immix_highest_used_block + 1;
    if (limit_b > immix_block_count) limit_b = immix_block_count;
    uint64_t limit_cards = limit_b * (IMMIX_BLOCK_SIZE / GC_CARD_SIZE);
    if (limit_cards > gc_card_table_size) limit_cards = gc_card_table_size;

    if (!gc_in_compacting_resize) {
        if (gc_poison == 1) {
            for (uint64_t c = 0; c < limit_cards; c++) {
                uint64_t dead_mask = gc_obj_start_bitmap[c] & ~gc_mark_bitmap[c];
                while (dead_mask != 0) {
                    int bit = __builtin_ctzll(dead_mask);
                    uint8_t* dead_hdr = old_gen_active_start + (c << GC_CARD_SHIFT) + ((uint64_t)bit << 3);
                    uint64_t header = *(uint64_t*)dead_hdr;
                    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
                    uint64_t type = header & HEAP_TYPE_MASK;
                    uint64_t dead_size = get_object_alloc_size(type, payload_size) + 8;
                    memset(dead_hdr, 0x55, dead_size);
                    dead_mask &= dead_mask - 1;
                }
            }
        }
        memcpy(gc_obj_start_bitmap, gc_mark_bitmap, gc_card_table_size * sizeof(uint64_t));
    }

    uint64_t total_live_lines = 0;
    uint64_t new_highest_used_block = 0;
    for (uint64_t b = 0; b < limit_b; b++) {
        if (!gc_in_compacting_resize) {
            memcpy(immix_blocks[b].line_marks, immix_blocks[b].mark_line_marks, IMMIX_LINES_PER_BLOCK);
        }
        uint8_t live_lines = 0;
        for (int l = 0; l < IMMIX_LINES_PER_BLOCK; l++) {
            if (immix_blocks[b].line_marks[l] != 0) {
                live_lines++;
            } else if (gc_poison == 1) {
                memset(old_gen_active_start + (b << IMMIX_BLOCK_SHIFT) + ((uint64_t)l << GC_LINE_SHIFT), 0x55, GC_LINE_SIZE);
            }
        }
        immix_blocks[b].marked_line_count = live_lines;
        immix_blocks[b].next_hole_line = 0;
        if (live_lines == 0) {
            immix_blocks[b].state = IMMIX_BLOCK_FREE;
        } else if (live_lines < IMMIX_LINES_PER_BLOCK) {
            immix_blocks[b].state = IMMIX_BLOCK_RECYCLABLE;
            new_highest_used_block = b;
        } else {
            immix_blocks[b].state = IMMIX_BLOCK_FULL;
            new_highest_used_block = b;
        }
        total_live_lines += live_lines;
    }

    immix_highest_used_block = new_highest_used_block;
    immix_current_block = 0;
    immix_cursor = NULL;
    immix_limit = NULL;
    immix_total_allocated_bytes = total_live_lines * GC_LINE_SIZE;
    old_gen_active_free = old_gen_active_start + immix_total_allocated_bytes;
    gc_reset_all_thread_tlabs();
}

static FILE* gc_trace_fp = NULL;
static pthread_mutex_t gc_trace_mutex = PTHREAD_MUTEX_INITIALIZER;
static struct timespec gc_trace_epoch_ts;
static volatile int gc_trace_sampler_running = 0;
static pthread_t gc_trace_sampler_pthread;
static int gc_trace_sample_interval_ms = 15;


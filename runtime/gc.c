#include "runtime.h"
#include "gc.h"
#include "ffi.h"
#include "stackmap.h"
#include "validator.h"
#include "primitives.h"
#include "threads.h"

// Generational Heap structures
__thread uint8_t* nursery_start = NULL;
__thread uint8_t* nursery_end = NULL;
__thread uint8_t* nursery_end_effective = NULL;

uint8_t* old_gen_space1 = NULL;
uint8_t* old_gen_space2 = NULL;
uint64_t old_gen_size = 0;
uint64_t old_gen_max_size = 8ULL * 1024 * 1024 * 1024; // 8GB default max

uint8_t* old_gen_active_start = NULL;
uint8_t* old_gen_active_free = NULL;
uint8_t* old_gen_active_end = NULL;

uint8_t* old_gen_inactive_start = NULL;
uint8_t* old_gen_inactive_end = NULL;

// Card Table & Immix Metadata
uint8_t* gc_card_table = NULL;
uint8_t* gc_card_table_biased = NULL;
uint64_t* gc_obj_start_bitmap = NULL;
uint64_t* gc_mark_bitmap = NULL;
uint64_t gc_card_table_size = 0;
immix_block_t* immix_blocks = NULL;
uint64_t immix_block_count = 0;

static uint64_t immix_current_block = 0;
static uint64_t immix_highest_used_block = 0;
static uint8_t* immix_cursor = NULL;
static uint8_t* immix_limit = NULL;
static uint64_t immix_total_allocated_bytes = 0;

// Worklist for transitive graph scanning
static uint8_t** gc_scan_worklist = NULL;
static uint64_t gc_scan_worklist_head = 0;
static uint64_t gc_scan_worklist_count = 0;
static uint64_t gc_scan_worklist_cap = 0;

// GC Telemetry Counters (SCHEME16_GC_STATS=1)
static int gc_stats_enabled = -1;
static uint64_t gc_stats_minor_count = 0;
static uint64_t gc_stats_major_count = 0;
static double gc_stats_minor_time_ms = 0.0;
static double gc_stats_major_time_ms = 0.0;
static double gc_stats_minor_max_ms = 0.0;
static double gc_stats_major_max_ms = 0.0;
static uint64_t gc_stats_dirty_cards_scanned = 0;
static uint64_t gc_stats_objects_promoted = 0;
static uint64_t gc_stats_objects_marked_in_place = 0;

// Remembered set (legacy compatibility)
__thread intptr_t** remembered_set = NULL;
__thread intptr_t remembered_set_count = 0;
__thread intptr_t remembered_set_capacity = 1048576; // 1M entries default

int gc_verbose = -1;
int gc_validate = -1;
int gc_poison = -1;
int gc_in_major_cycle = 0;
int gc_in_compacting_resize = 0;
int consecutive_high_old_gen_majors = 0;
volatile int old_gen_resize_pending = 0;
uint64_t gc_cycle_count = 0;
volatile int gc_debug = -1;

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

static void trace_stack_chain(thread_t* t, void** callee_frame) REQUIRES(thread_table_mutex) {
    if (callee_frame == NULL) return;
    void** curr = (void**)callee_frame[0];

    while (curr != NULL) {
        if (((uintptr_t)curr & 7) != 0 || (uintptr_t)curr < 0x1000) {
            break;
        }
        if (curr == (void**)t->stack_bottom) {
            break;
        }
        void* saved_rbp = curr[0];
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);

        if (sm != NULL) {
            for (uint64_t j = 0; j < sm->local_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack local slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack arg slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
        } else if (curr == t->stack_bottom) {
            intptr_t eff_frame_size = (t->entry_frame_size > 0) ? t->entry_frame_size : ((t == &main_thread) ? scheme_entry_frame_size : 0);
            for (intptr_t i = 1; i < eff_frame_size; i++) {
                intptr_t* slot_ptr = (intptr_t*)((uint8_t*)curr - (i * 8));
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack arg slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
        }

        if (saved_rbp == t->stack_bottom || saved_rbp == NULL) {
            break;
        }
        int is_ffi_saved = 0;
        for (int d = 0; d < t->ffi_depth; d++) {
            if (saved_rbp == t->ffi_saved_rbp[d] || saved_rbp == t->ffi_entry_bottom_rbp[d]) {
                is_ffi_saved = 1;
                break;
            }
        }
        if (is_ffi_saved) {
            break;
        }
        if (((uintptr_t)saved_rbp & 7) != 0 || (uintptr_t)saved_rbp < 0x1000) {
            break;
        }
        callee_frame = curr;
        curr = (void**)saved_rbp;
    }
}

void trace_stack_for_thread(thread_t* t, void* rbp_val) REQUIRES(thread_table_mutex) {
    if (t->stack_bottom == NULL) return;
    void* fake_frame[2];
    void** callee_frame;
    if (t->blocking_c_call_return_address) {
        fake_frame[0] = t->last_scheme_rbp;
        fake_frame[1] = t->blocking_c_call_return_address;
        callee_frame = fake_frame;
    } else {
        callee_frame = (void**)rbp_val;
    }
    trace_stack_chain(t, callee_frame);

    for (int d = 0; d < t->ffi_depth; d++) {
        if (t->ffi_saved_rbp[d] && t->ffi_saved_ret_addr[d]) {
            void* ffi_frame[2] = { t->ffi_saved_rbp[d], t->ffi_saved_ret_addr[d] };
            trace_stack_chain(t, ffi_frame);
        }
    }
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
    uint64_t header = *(uint64_t*)scan;
    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    uint64_t type = header & HEAP_TYPE_MASK;
    intptr_t* payload = (intptr_t*)(scan + 8);

    if (type == TYPE_PAIR || type == TYPE_RATIONAL || type == TYPE_COMPLEX) {
        if (is_heap_ptr(payload[0])) {
            validate_heap_pointer(payload[0], "pair/rational/complex slot 0 during heap scan", &payload[0]);
            payload[0] = forward(payload[0]);
        }
        if (is_heap_ptr(payload[1])) {
            validate_heap_pointer(payload[1], "pair/rational/complex slot 1 during heap scan", &payload[1]);
            payload[1] = forward(payload[1]);
        }
    } else if (type == TYPE_MUTEX || type == TYPE_CONDVAR) {
        void* native_ptr = *(void**)payload;
        if (native_ptr) {
            mark_native_handle_live(native_ptr);
        }
    } else if (type == TYPE_CLOSURE) {
        uint64_t captured_count = (payload_size / 8) - 1;
        for (uint64_t i = 0; i < captured_count; i++) {
            intptr_t old_val = payload[1 + i];
            if (is_heap_ptr(old_val)) {
                validate_heap_pointer(old_val, "closure captured variable during heap scan", &payload[1 + i]);
                payload[1 + i] = forward(old_val);
            }
        }
    } else if (type == TYPE_CONTINUATION) {
        if (is_heap_ptr(payload[CONTINUATION_SLOT_EX_HANDLER])) {
            validate_heap_pointer(payload[CONTINUATION_SLOT_EX_HANDLER], "continuation handler during GC", &payload[CONTINUATION_SLOT_EX_HANDLER]);
            payload[CONTINUATION_SLOT_EX_HANDLER] = forward(payload[CONTINUATION_SLOT_EX_HANDLER]);
        }
        intptr_t* scheme_rbp = (intptr_t*)payload[CONTINUATION_SLOT_RBP];
        intptr_t* scheme_rsp = (intptr_t*)payload[CONTINUATION_SLOT_RSP];
        uint8_t* stack_buf = (uint8_t*)&payload[CONTINUATION_SLOT_STACK_DATA];
        intptr_t stack_offset = stack_buf - (uint8_t*)scheme_rsp;
        void* cont_stack_bottom = (void*)payload[CONTINUATION_SLOT_STACK_BOTTOM];

        void** w_curr = (void**)scheme_rbp;
        void* curr_ret_addr = (void*)payload[CONTINUATION_SLOT_RET_ADDR];

        while (w_curr != NULL) {
            void** curr_copied = (void**)((uint8_t*)w_curr + stack_offset);
            if (w_curr == (void**)cont_stack_bottom) {
                break;
            }
            void* next_ret_addr = curr_copied[1];
            stackmap_entry_t* sm = get_stackmap_entry(curr_ret_addr);
            if (sm != NULL) {
                for (uint64_t j = 0; j < sm->local_count; j++) {
                    intptr_t* slot_ptr = (intptr_t*)curr_copied - 1 - j;
                    intptr_t val = *slot_ptr;
                    if (is_heap_ptr(val)) {
                        validate_heap_pointer(val, "continuation stack local during heap scan", slot_ptr);
                        *slot_ptr = forward(val);
                    }
                }
                for (uint64_t j = 0; j < sm->arg_count; j++) {
                    intptr_t* slot_ptr = (intptr_t*)curr_copied - sm->frame_size_in_words - 1 - j;
                    intptr_t val = *slot_ptr;
                    if (is_heap_ptr(val)) {
                        validate_heap_pointer(val, "continuation stack arg during heap scan", slot_ptr);
                        *slot_ptr = forward(val);
                    }
                }
            }
            curr_ret_addr = next_ret_addr;
            w_curr = (void**)curr_copied[0];
        }
    } else if (type == TYPE_DOWNWARD_CONTINUATION) {
        if (is_heap_ptr(payload[DOWNWARD_CONT_SLOT_EX_HANDLER])) {
            validate_heap_pointer(payload[DOWNWARD_CONT_SLOT_EX_HANDLER], "downward continuation exception handler during GC", &payload[DOWNWARD_CONT_SLOT_EX_HANDLER]);
            payload[DOWNWARD_CONT_SLOT_EX_HANDLER] = forward(payload[DOWNWARD_CONT_SLOT_EX_HANDLER]);
        }
    } else if (type == TYPE_VECTOR) {
        uint64_t element_count = payload_size / 8;
        for (uint64_t i = 0; i < element_count; i++) {
            if (is_heap_ptr(payload[i])) {
                validate_heap_pointer(payload[i], "vector element during heap scan", &payload[i]);
                payload[i] = forward(payload[i]);
            }
        }
    } else if (type == TYPE_PORT) {
        if (is_heap_ptr(payload[1])) {
            validate_heap_pointer(payload[1], "port filename during heap scan", &payload[1]);
            payload[1] = forward(payload[1]);
        }
    } else if (type == TYPE_THREAD) {
        if (is_heap_ptr(payload[1])) {
            validate_heap_pointer(payload[1], "thread thunk during heap scan", &payload[1]);
            payload[1] = forward(payload[1]);
        }
    }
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

static void gc_scan_single_object_local(thread_t* self, uint8_t* scan) {
    uint64_t header = *(uint64_t*)scan;
    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    uint64_t type = header & HEAP_TYPE_MASK;
    intptr_t* payload = (intptr_t*)(scan + 8);

    if (type == TYPE_PAIR || type == TYPE_RATIONAL || type == TYPE_COMPLEX) {
        if (is_heap_ptr(payload[0])) payload[0] = evacuate_value_local(self, payload[0]);
        if (is_heap_ptr(payload[1])) payload[1] = evacuate_value_local(self, payload[1]);
    } else if (type == TYPE_CLOSURE) {
        uint64_t captured_count = (payload_size / 8) - 1;
        for (uint64_t i = 0; i < captured_count; i++) {
            if (is_heap_ptr(payload[1 + i])) {
                payload[1 + i] = evacuate_value_local(self, payload[1 + i]);
            }
        }
    } else if (type == TYPE_CONTINUATION) {
        if (is_heap_ptr(payload[CONTINUATION_SLOT_EX_HANDLER])) {
            payload[CONTINUATION_SLOT_EX_HANDLER] = evacuate_value_local(self, payload[CONTINUATION_SLOT_EX_HANDLER]);
        }
        intptr_t* scheme_rbp = (intptr_t*)payload[CONTINUATION_SLOT_RBP];
        intptr_t* scheme_rsp = (intptr_t*)payload[CONTINUATION_SLOT_RSP];
        uint8_t* stack_buf = (uint8_t*)&payload[CONTINUATION_SLOT_STACK_DATA];
        intptr_t stack_offset = stack_buf - (uint8_t*)scheme_rsp;
        void* cont_stack_bottom = (void*)payload[CONTINUATION_SLOT_STACK_BOTTOM];

        void** w_curr = (void**)scheme_rbp;
        void* curr_ret_addr = (void*)payload[CONTINUATION_SLOT_RET_ADDR];

        while (w_curr != NULL) {
            void** curr_copied = (void**)((uint8_t*)w_curr + stack_offset);
            if (w_curr == (void**)cont_stack_bottom) {
                break;
            }
            void* next_ret_addr = curr_copied[1];
            stackmap_entry_t* sm = get_stackmap_entry(curr_ret_addr);
            if (sm != NULL) {
                for (uint64_t j = 0; j < sm->local_count; j++) {
                    intptr_t* slot_ptr = (intptr_t*)curr_copied - 1 - j;
                    if (is_heap_ptr(*slot_ptr)) *slot_ptr = evacuate_value_local(self, *slot_ptr);
                }
                for (uint64_t j = 0; j < sm->arg_count; j++) {
                    intptr_t* slot_ptr = (intptr_t*)curr_copied - sm->frame_size_in_words - 1 - j;
                    if (is_heap_ptr(*slot_ptr)) *slot_ptr = evacuate_value_local(self, *slot_ptr);
                }
            }
            curr_ret_addr = next_ret_addr;
            w_curr = (void**)curr_copied[0];
        }
    } else if (type == TYPE_DOWNWARD_CONTINUATION) {
        if (is_heap_ptr(payload[DOWNWARD_CONT_SLOT_EX_HANDLER])) {
            payload[DOWNWARD_CONT_SLOT_EX_HANDLER] = evacuate_value_local(self, payload[DOWNWARD_CONT_SLOT_EX_HANDLER]);
        }
    } else if (type == TYPE_VECTOR) {
        uint64_t element_count = payload_size / 8;
        for (uint64_t i = 0; i < element_count; i++) {
            if (is_heap_ptr(payload[i])) payload[i] = evacuate_value_local(self, payload[i]);
        }
    } else if (type == TYPE_PORT) {
        if (is_heap_ptr(payload[1])) payload[1] = evacuate_value_local(self, payload[1]);
    } else if (type == TYPE_THREAD) {
        if (is_heap_ptr(payload[1])) payload[1] = evacuate_value_local(self, payload[1]);
    }
}

static void gc_drain_local_scan_worklist(thread_t* self) {
    while (self->local_scan_worklist_head < self->local_scan_worklist_count) {
        uint8_t* hdr_addr = self->local_scan_worklist[self->local_scan_worklist_head++];
        gc_scan_single_object_local(self, hdr_addr);
    }
    self->local_scan_worklist_head = 0;
    self->local_scan_worklist_count = 0;
}

static void trace_stack_chain_local(thread_t* t, void** callee_frame) {
    if (callee_frame == NULL) return;
    void** curr = (void**)callee_frame[0];

    while (curr != NULL) {
        if (((uintptr_t)curr & 7) != 0 || (uintptr_t)curr < 0x1000) {
            break;
        }
        if (curr == (void**)t->stack_bottom) {
            break;
        }
        void* saved_rbp = curr[0];
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);

        if (sm != NULL) {
            for (uint64_t j = 0; j < sm->local_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    *slot_ptr = evacuate_value_local(t, val);
                }
            }
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    *slot_ptr = evacuate_value_local(t, val);
                }
            }
        } else if (curr == t->stack_bottom) {
            intptr_t eff_frame_size = (t->entry_frame_size > 0) ? t->entry_frame_size : ((t == &main_thread) ? scheme_entry_frame_size : 0);
            for (intptr_t i = 1; i < eff_frame_size; i++) {
                intptr_t* slot_ptr = (intptr_t*)((uint8_t*)curr - (i * 8));
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    *slot_ptr = evacuate_value_local(t, val);
                }
            }
        }

        if (saved_rbp == t->stack_bottom || saved_rbp == NULL) {
            break;
        }
        int is_ffi_saved = 0;
        for (int d = 0; d < t->ffi_depth; d++) {
            if (saved_rbp == t->ffi_saved_rbp[d] || saved_rbp == t->ffi_entry_bottom_rbp[d]) {
                is_ffi_saved = 1;
                break;
            }
        }
        if (is_ffi_saved) {
            break;
        }
        if (((uintptr_t)saved_rbp & 7) != 0 || (uintptr_t)saved_rbp < 0x1000) {
            break;
        }
        callee_frame = curr;
        curr = (void**)saved_rbp;
    }
}

static void trace_stack_for_thread_local(thread_t* t, void* rbp_val) {
    if (t->stack_bottom == NULL) return;
    void* fake_frame[2];
    void** callee_frame;
    if (t->blocking_c_call_return_address) {
        fake_frame[0] = t->last_scheme_rbp;
        fake_frame[1] = t->blocking_c_call_return_address;
        callee_frame = fake_frame;
    } else {
        callee_frame = (void**)rbp_val;
    }
    trace_stack_chain_local(t, callee_frame);

    for (int d = 0; d < t->ffi_depth; d++) {
        if (t->ffi_saved_rbp[d] && t->ffi_saved_ret_addr[d]) {
            void* ffi_frame[2] = { t->ffi_saved_rbp[d], t->ffi_saved_ret_addr[d] };
            trace_stack_chain_local(t, ffi_frame);
        }
    }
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

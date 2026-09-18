#ifndef GC_H
#define GC_H

#include "runtime.h"

// Generational & Immix Heap structures
#define GC_CARD_SHIFT 9
#define GC_CARD_SIZE  (1ULL << GC_CARD_SHIFT) // 512 bytes per card
#define GC_LINE_SHIFT 8
#define GC_LINE_SIZE  (1ULL << GC_LINE_SHIFT) // 256 bytes per Immix line
#define IMMIX_BLOCK_SHIFT 15
#define IMMIX_BLOCK_SIZE  (1ULL << IMMIX_BLOCK_SHIFT) // 32768 bytes (32 KB) per Immix block
#define IMMIX_LINES_PER_BLOCK (IMMIX_BLOCK_SIZE / GC_LINE_SIZE) // 128 lines per block

typedef enum {
    IMMIX_BLOCK_FREE = 0,
    IMMIX_BLOCK_RECYCLABLE = 1,
    IMMIX_BLOCK_FULL = 2
} immix_block_state_t;

typedef struct {
    uint8_t line_marks[IMMIX_LINES_PER_BLOCK];      // 0 = free hole, 1 = occupied
    uint8_t mark_line_marks[IMMIX_LINES_PER_BLOCK]; // marked live during Major GC
    uint8_t state;
    uint8_t marked_line_count;
    uint16_t next_hole_line;
} immix_block_t;

extern __thread uint8_t* nursery_start;
extern __thread uint8_t* nursery_end;
extern __thread uint8_t* nursery_end_effective;

extern uint8_t* old_gen_space1;
extern uint8_t* old_gen_space2;
extern uint64_t old_gen_size;
extern uint64_t old_gen_max_size;

extern uint8_t* old_gen_active_start;
extern uint8_t* old_gen_active_free;
extern uint8_t* old_gen_active_end;

extern uint8_t* old_gen_inactive_start;
extern uint8_t* old_gen_inactive_end;

// Card Table & Immix Metadata
extern uint8_t* gc_card_table;
extern uint8_t* gc_card_table_biased;
extern uint64_t* gc_obj_start_bitmap;
extern uint64_t* gc_mark_bitmap;
extern uint64_t gc_card_table_size;
extern immix_block_t* immix_blocks;
extern uint64_t immix_block_count;

// Remembered set (legacy compatibility)
extern __thread intptr_t** remembered_set;
extern __thread intptr_t remembered_set_count;
extern __thread intptr_t remembered_set_capacity;

// GC flags & status
extern int gc_verbose;
extern int gc_validate;
extern int gc_poison;
extern int gc_in_major_cycle;
extern int gc_in_compacting_resize;
extern int consecutive_high_old_gen_majors;
extern volatile int old_gen_resize_pending;
extern uint64_t gc_cycle_count;
extern volatile int gc_debug;

void scheme_remembered_set_overflow(intptr_t* slot);
void gc_init_immix_heap(uint8_t* start, uint64_t size_bytes);
void gc_free_immix_metadata(void);
void gc_mark_card(void* slot);
void gc_record_object_start(uint8_t* hdr_addr);
uint8_t* immix_allocate_old_gen(uint64_t total_object_size);
uint8_t* immix_allocate_old_gen_mutator(uint64_t total_object_size);
uint8_t* immix_allocate_old_gen_local(thread_t* self, uint64_t total_object_size);
void gc_print_stats_summary(void);

// Helper & forwarding functions
int is_in_nursery(void* ptr);
int should_forward(void* ptr);
int is_heap_ptr(intptr_t val);
int is_char(intptr_t val);
uint64_t get_object_alloc_size(uint64_t type, uint64_t payload_size);
intptr_t forward(intptr_t val);
void refresh_nursery_registers(thread_t* self);
int is_in_nursery(void* ptr) REQUIRES(thread_table_mutex);
uint8_t* gc_acquire_nursery_buffer(uint64_t size);
void gc_retire_thread_nursery(thread_t* t);

// Stack tracing & collector entry points
void trace_stack_for_thread(thread_t* t, void* rbp_val);
void scheme_collect_garbage_internal(void) REQUIRES(thread_table_mutex);
void scheme_collect_garbage_local(void);
void scheme_collect_garbage_local_with_roots(thread_t* self, intptr_t* extra_roots, int extra_root_count);

static inline void gc_push_extra_roots(intptr_t* roots, int count, intptr_t** prev_roots_out, int* prev_count_out) {
    thread_t* self = current_thread_descriptor;
    if (self) {
        *prev_roots_out = self->local_gc_extra_roots;
        *prev_count_out = self->local_gc_extra_root_count;
        self->local_gc_extra_roots = roots;
        self->local_gc_extra_root_count = count;
        int d = self->extra_root_stack_depth;
        if (d >= 0 && d < 8) {
            self->extra_root_stack_ptrs[d] = roots;
            self->extra_root_stack_counts[d] = count;
            self->extra_root_stack_depth = d + 1;
        }
    } else {
        *prev_roots_out = NULL;
        *prev_count_out = 0;
    }
}

static inline void gc_pop_extra_roots(intptr_t* prev_roots, int prev_count) {
    thread_t* self = current_thread_descriptor;
    if (self) {
        if (self->extra_root_stack_depth > 0) {
            self->extra_root_stack_depth--;
        }
        self->local_gc_extra_roots = prev_roots;
        self->local_gc_extra_root_count = prev_count;
    }
}

void scheme_collect_garbage(void);
void scheme_collect_garbage_major(void) REQUIRES(thread_table_mutex);
intptr_t scheme_collect_garbage_custom(intptr_t type, intptr_t debug_val);

// Exception & dynamic wind handlers
void scheme_push_exception_handler(intptr_t handler);
void scheme_pop_exception_handler(void);
intptr_t scheme_get_current_handler(void);
intptr_t scheme_get_active_winds(void);
void scheme_set_active_winds(intptr_t winds);

// GC Visualization & Telemetry Trace Engine
void gc_trace_init(void);
void gc_trace_shutdown(void);
intptr_t scheme_gc_trace_phase(intptr_t worker_id_val, intptr_t bench_str_val, intptr_t phase_str_val);

// Continuation capture & restoration
intptr_t scheme_capture_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid);
intptr_t scheme_capture_downward_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid);
void scheme_restore_continuation(intptr_t cont_obj, intptr_t val);
intptr_t safe_call_scheme_entry(intptr_t (*entry)(void*, void*), void* nursery_start, void* nursery_end);

#endif // GC_H

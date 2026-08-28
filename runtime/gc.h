#ifndef GC_H
#define GC_H

#include "runtime.h"

// Generational Heap structures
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

// Remembered set
extern __thread intptr_t** remembered_set;
extern __thread intptr_t remembered_set_count;
extern __thread intptr_t remembered_set_capacity;

// GC flags & status
extern int gc_verbose;
extern int gc_validate;
extern int gc_poison;
extern int gc_in_major_cycle;
extern int consecutive_high_old_gen_majors;
extern volatile int old_gen_resize_pending;
extern uint64_t gc_cycle_count;
extern volatile int gc_debug;

void scheme_remembered_set_overflow(intptr_t* slot);

// Helper & forwarding functions
int is_in_nursery(void* ptr);
int should_forward(void* ptr);
int is_heap_ptr(intptr_t val);
int is_char(intptr_t val);
uint64_t get_object_alloc_size(uint64_t type, uint64_t payload_size);
intptr_t forward(intptr_t val);
void refresh_nursery_registers(thread_t* self);

// Stack tracing & collector entry points
void trace_stack_for_thread(thread_t* t, void* rbp_val);
void scheme_collect_garbage_internal(void);
void scheme_collect_garbage(void);
void scheme_collect_garbage_major(void);
intptr_t scheme_collect_garbage_custom(intptr_t type, intptr_t debug_val);

// Exception & dynamic wind handlers
void scheme_push_exception_handler(intptr_t handler);
void scheme_pop_exception_handler(void);
intptr_t scheme_get_current_handler(void);
intptr_t scheme_get_active_winds(void);
void scheme_set_active_winds(intptr_t winds);

// Continuation capture & restoration
intptr_t scheme_capture_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid);
intptr_t scheme_capture_downward_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid);
void scheme_restore_continuation(intptr_t cont_obj, intptr_t val);
intptr_t safe_call_scheme_entry(intptr_t (*entry)(void*, void*), void* nursery_start, void* nursery_end);

#endif // GC_H

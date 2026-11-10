#ifndef RUNTIME_H
#define RUNTIME_H

#define _GNU_SOURCE
#include <stdio.h>
#ifdef __linux__
#include <sys/prctl.h>
#ifndef PR_SET_PTRACER
#define PR_SET_PTRACER 0x59616d61
#endif
#ifndef PR_SET_PTRACER_ANY
#define PR_SET_PTRACER_ANY ((unsigned long)-1)
#endif
#endif
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
#include <stddef.h>
#include <dlfcn.h>
#include <unistd.h>
#include <math.h>
#include <time.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <ucontext.h>
#include <semaphore.h>
#include <sched.h>
#include <stdbool.h>

// Thread Safety Analysis annotations (Clang -Wthread-safety support)
#if defined(__clang__)
#define THREAD_ANNOTATION_ATTRIBUTE__(x)   __attribute__((x))
#else
#define THREAD_ANNOTATION_ATTRIBUTE__(x)
#endif

#define CAPABILITY(x) \
  THREAD_ANNOTATION_ATTRIBUTE__(capability(x))
#define GUARDED_BY(x) \
  THREAD_ANNOTATION_ATTRIBUTE__(guarded_by(x))
#define PT_GUARDED_BY(x) \
  THREAD_ANNOTATION_ATTRIBUTE__(pt_guarded_by(x))
#define REQUIRES(...) \
  THREAD_ANNOTATION_ATTRIBUTE__(requires_capability(__VA_ARGS__))
#define ACQUIRES(...) \
  THREAD_ANNOTATION_ATTRIBUTE__(acquire_capability(__VA_ARGS__))
#define RELEASES(...) \
  THREAD_ANNOTATION_ATTRIBUTE__(release_capability(__VA_ARGS__))
#define EXCLUDES(...) \
  THREAD_ANNOTATION_ATTRIBUTE__(locks_excluded(__VA_ARGS__))
#define NO_THREAD_SAFETY_ANALYSIS \
  THREAD_ANNOTATION_ATTRIBUTE__(no_thread_safety_analysis)

// Thread-safe mutex capability wrapper for static analysis
typedef struct CAPABILITY("mutex") {
    pthread_mutex_t raw;
} scheme_rt_mutex_t;

#define SCHEME_RT_MUTEX_INITIALIZER { .raw = PTHREAD_MUTEX_INITIALIZER }

static inline int scheme_rt_mutex_init(scheme_rt_mutex_t* m, const pthread_mutexattr_t* attr) {
    return pthread_mutex_init(&m->raw, attr);
}

static inline int scheme_rt_mutex_lock(scheme_rt_mutex_t* m) ACQUIRES(m) NO_THREAD_SAFETY_ANALYSIS {
    return pthread_mutex_lock(&m->raw);
}

static inline int scheme_rt_mutex_unlock(scheme_rt_mutex_t* m) RELEASES(m) NO_THREAD_SAFETY_ANALYSIS {
    return pthread_mutex_unlock(&m->raw);
}

static inline int scheme_rt_mutex_destroy(scheme_rt_mutex_t* m) {
    return pthread_mutex_destroy(&m->raw);
}

static inline int scheme_rt_cond_wait(pthread_cond_t* cond, scheme_rt_mutex_t* m) REQUIRES(m) NO_THREAD_SAFETY_ANALYSIS {
    return pthread_cond_wait(cond, &m->raw);
}

// Compiler optimization attribute helper
#if defined(__clang__)
#define SCHEME_OPTNONE __attribute__((noinline, optnone))
#elif defined(__GNUC__)
#define SCHEME_OPTNONE __attribute__((noinline, optimize("O0")))
#else
#define SCHEME_OPTNONE __attribute__((noinline))
#endif

// Fixnum tagging layouts
#define FIXNUM_TAG          0
#define FIXNUM_MASK         7
#define FIXNUM_SHIFT        3
#define UNTAG_FIXNUM(v)     (((intptr_t)(v)) >> FIXNUM_SHIFT)
#define TAG_FIXNUM(n)       (((intptr_t)(n)) << FIXNUM_SHIFT)

// Heap tagging layouts
#define HEAP_PTR_TAG        1
#define HEAP_PTR_MASK       7
#define CHAR_TAG            2
#define CHAR_MASK           7

// Heap pointer tagging and untagging
#define UNTAG_HEAP_PTR(val)       ((void*)((intptr_t)(val) - HEAP_PTR_TAG))
#define TAG_HEAP_PTR(ptr)         ((intptr_t)(ptr) | HEAP_PTR_TAG)

// Header navigation from payload pointer (untagged)
#define PAYLOAD_TO_HEADER_PTR(payload) ((uint64_t*)((char*)(payload) - sizeof(uint64_t)))
#define PAYLOAD_TO_HEADER(payload)     (*PAYLOAD_TO_HEADER_PTR(payload))
#define SET_PAYLOAD_HEADER(payload, h) (*PAYLOAD_TO_HEADER_PTR(payload) = (uint64_t)(h))

// Header navigation directly from tagged Scheme heap pointer
#define GET_HEADER_PTR(val)            PAYLOAD_TO_HEADER_PTR(UNTAG_HEAP_PTR(val))
#define GET_OBJECT_HEADER(val)         (*GET_HEADER_PTR(val))
#define SET_OBJECT_HEADER(val, h)      (*GET_HEADER_PTR(val) = (uint64_t)(h))

// Heap object header layout (post 4-bit tag migration)
#define HEAP_TYPE_SHIFT     4
#define HEAP_TYPE_MASK      15
#define GET_PAYLOAD_SIZE(header) (((header) >> HEAP_TYPE_SHIFT) & 0xFFFFFFFFULL)

// Record Allocation Space Identifier (ASID) encoding
#define RECORD_ASID_SHIFT   36
#define ENCODE_ASID(asid)   (((uint64_t)(asid)) << RECORD_ASID_SHIFT)
#define MAKE_HEADER(payload_size_bytes, type_tag, asid) \
    ((((uint64_t)(payload_size_bytes)) << HEAP_TYPE_SHIFT) | \
     (((uint64_t)(type_tag)) & HEAP_TYPE_MASK) | \
     ENCODE_ASID(asid))

// Type tags for heap objects
#define TYPE_PAIR          0
#define TYPE_CLOSURE       1
#define TYPE_STRING        2
#define TYPE_CONTINUATION  3
#define TYPE_VECTOR        4
#define TYPE_BYTEVECTOR    5
#define TYPE_FLONUM        6
#define TYPE_PORT          7
#define TYPE_RATIONAL      8
#define TYPE_COMPLEX       9
#define TYPE_THREAD        10
#define TYPE_MUTEX         11
#define TYPE_CONDVAR       12
#define TYPE_BIGNUM        13
#define TYPE_DOWNWARD_CONTINUATION 14
#define TYPE_C_POINTER     15
#define MAX_HEAP_TYPE      TYPE_C_POINTER

// Scheme immediate values
#define SCHEME_FALSE_VAL   ((intptr_t)0x2F) // 47:  #f
#define SCHEME_TRUE_VAL    ((intptr_t)0x6F) // 111: #t
#define SCHEME_NIL_VAL     ((intptr_t)0x13) // 19:  '()
#define SCHEME_VOID_VAL    ((intptr_t)0x4F) // 79:  #<void>
#define SCHEME_EOF_VAL     ((intptr_t)0x3F) // 63:  #<eof>
#define SCHEME_FLONUM_HDR  ((uint64_t)134)  // (8 << 4) | TYPE_FLONUM = 128 + 6 = 134

#define SCHEME_BOOL_VAL(b) ((b) ? SCHEME_TRUE_VAL : SCHEME_FALSE_VAL)

// Linux x86-64 System Call Numbers (for reference / low-level runtime)
#define SYS_READ_NR        0
#define SYS_WRITE_NR       1
#define SYS_OPEN_NR        2
#define SYS_CLOSE_NR       3
#define SYS_EXIT_NR        60

// Full Continuation Frame Metadata Layout
#define CONTINUATION_SLOT_RBP           0
#define CONTINUATION_SLOT_RSP           1
#define CONTINUATION_SLOT_STACK_BYTES   2
#define CONTINUATION_SLOT_RET_ADDR      3
#define CONTINUATION_SLOT_STACK_BOTTOM  4
#define CONTINUATION_SLOT_SAVED_RBX     5
#define CONTINUATION_SLOT_SAVED_R12     6
#define CONTINUATION_SLOT_SAVED_R13     7
#define CONTINUATION_SLOT_EX_HANDLER    8
#define CONTINUATION_METADATA_WORDS     9
#define CONTINUATION_SLOT_STACK_DATA    9

// Downward Continuation Frame Layout
#define DOWNWARD_CONT_SLOT_RBP          0
#define DOWNWARD_CONT_SLOT_RSP          1
#define DOWNWARD_CONT_SLOT_RET_ADDR     2
#define DOWNWARD_CONT_SLOT_STACK_BOTTOM 3
#define DOWNWARD_CONT_SLOT_EX_HANDLER   4
#define DOWNWARD_CONT_SLOT_SAVED_RBX    5
#define DOWNWARD_CONT_SLOT_SAVED_R12    6
#define DOWNWARD_CONT_SLOT_SAVED_R13    7
#define DOWNWARD_CONTINUATION_WORDS     8

typedef enum {
    THREAD_RUNNING,
    THREAD_SUSPEND_PENDING,
    THREAD_SUSPENDED,
    THREAD_TERMINATED,
    THREAD_BLOCKED
} thread_state_t;

typedef struct {
    pthread_t sys_thread;
    uint8_t* nursery_start;
    uint8_t* nursery_end;
    void* stack_bottom;
    void* saved_rbp;
    void* saved_rsp;
    volatile thread_state_t state;
    intptr_t thunk;
    intptr_t result;
    intptr_t*** remembered_set_ptr;
    intptr_t* remembered_set_count_ptr;
    intptr_t* volatile* active_syscall_buffer_ptr;
    void* last_scheme_rbp;
    volatile int initialized;
    intptr_t** remembered_set_base;
    ucontext_t* saved_context;
    intptr_t saved_rbx;
    intptr_t saved_r12;
    intptr_t saved_r13;
    void* blocking_c_call_return_address;
    intptr_t exception_handler;
    intptr_t active_wind_handlers;
    uint8_t* nursery_free;
    uint8_t* nursery_end_effective;
    intptr_t c_saved_rbx;
    intptr_t c_saved_r12;
    intptr_t c_saved_r13;
    uint64_t bytes_promoted_this_cycle;
    int consecutive_high_promotions;
    uint64_t last_seen_gc_cycle;
    int blocking_call_depth;
    void* ffi_saved_rbp[16];
    void* ffi_saved_ret_addr[16];
    intptr_t ffi_saved_rbx[16];
    intptr_t ffi_saved_r12[16];
    intptr_t ffi_saved_r13[16];
    int ffi_depth;
    void* ffi_entry_bottom_rbp[16];
    intptr_t entry_frame_size;
    int thread_index;
    char active_task_label[64];
    char active_phase_label[32];
    uint64_t nursery_used_at_gc_start;
    uint64_t nursery_cap_at_gc_start;
    uint64_t immix_local_block;
    uint8_t* immix_local_cursor;
    uint8_t* immix_local_limit;
    uint64_t immix_local_overflow_block;
    uint8_t* immix_local_overflow_cursor;
    uint8_t* immix_local_overflow_limit;
    uint8_t** local_scan_worklist;
    uint64_t local_scan_worklist_count;
    uint64_t local_scan_worklist_head;
    uint64_t local_scan_worklist_cap;
    intptr_t* local_gc_extra_roots;
    int local_gc_extra_root_count;
    intptr_t* extra_root_stack_ptrs[8];
    int extra_root_stack_counts[8];
    int extra_root_stack_depth;
} thread_t;

#include "scheme16_offsets.h"


#define REMEMBERED_SET_CAPACITY 1048576

_Static_assert(offsetof(thread_t, nursery_start) == 8, "thread_t.nursery_start offset must be 8");
_Static_assert(offsetof(thread_t, nursery_end) == 16, "thread_t.nursery_end offset must be 16");
_Static_assert(offsetof(thread_t, remembered_set_count_ptr) == 80, "thread_t.remembered_set_count_ptr offset must be 80");
_Static_assert(offsetof(thread_t, last_scheme_rbp) == 96, "thread_t.last_scheme_rbp offset must be 96");
_Static_assert(offsetof(thread_t, remembered_set_base) == 112, "thread_t.remembered_set_base offset must be 112");
_Static_assert(offsetof(thread_t, saved_rbx) == 128, "thread_t.saved_rbx offset must be 128");
_Static_assert(offsetof(thread_t, saved_r12) == 136, "thread_t.saved_r12 offset must be 136");
_Static_assert(offsetof(thread_t, saved_r13) == 144, "thread_t.saved_r13 offset must be 144");
_Static_assert(offsetof(thread_t, blocking_c_call_return_address) == 152, "thread_t.blocking_c_call_return_address offset must be 152");
_Static_assert(offsetof(thread_t, nursery_free) == 176, "thread_t.nursery_free offset must be 176");
_Static_assert(offsetof(thread_t, nursery_end_effective) == 184, "thread_t.nursery_end_effective offset must be 184");
_Static_assert(offsetof(thread_t, c_saved_rbx) == 192, "thread_t.c_saved_rbx offset must be 192");
_Static_assert(offsetof(thread_t, c_saved_r12) == 200, "thread_t.c_saved_r12 offset must be 200");
_Static_assert(offsetof(thread_t, c_saved_r13) == 208, "thread_t.c_saved_r13 offset must be 208");

typedef struct symbol_entry {
    const char* name;
    uint32_t hash;
    intptr_t symbol_val;
    struct symbol_entry* next;
} symbol_entry_t;

typedef struct {
    void* label;
    uint64_t local_count;
    uint64_t frame_size_in_words;
    uint64_t arg_count;
} stackmap_entry_t;

typedef struct {
    void* proc_addr;
    const char* orig_name;
} scheme_debug_symbol_entry_t;

typedef struct {
    const char* module_name;
    uint64_t* stackmaps;
    uint64_t* closure_maps;
    intptr_t** global_roots;
    const scheme_debug_symbol_entry_t* debug_symbols;
    uint64_t debug_symbols_count;
    void* text_start;
    void* text_end;
} scheme_module_descriptor_t;

void scheme_register_static_module(const scheme_module_descriptor_t* mod);
void scheme_register_module_debug_symbols(const scheme_debug_symbol_entry_t* syms, uint64_t count);

typedef struct ProfSampleNode {
    const char* proc_name;
    uint64_t count;
    struct ProfSampleNode* next;
} prof_sample_node_t;

typedef struct {
    uint32_t id;
    const char* proc_name;
    const char* type_name;
} allocation_site_t;

typedef struct {
    uint64_t count;
    uint64_t bytes;
} site_stats_t;

#define MAX_THREADS 128
#define MAX_DYNAMIC_SO 1024
#define HASH_TABLE_SIZE 131072

extern scheme_rt_mutex_t thread_table_mutex;
extern int active_thread_count GUARDED_BY(thread_table_mutex);
extern thread_t* active_threads[MAX_THREADS] GUARDED_BY(thread_table_mutex);
extern scheme_rt_mutex_t resume_mutex;
extern scheme_rt_mutex_t symbol_table_mutex;

// Forward declarations
void* k_get_scheme_stackmaps(void);
void* k_get_current_thread(void);
int64_t k_get_active_threads(void** threads_out, int64_t max_count);
int64_t k_get_scheme_entry_frame_size(void);
void* k_get_scheme_global_roots(void);
void* k_get_caller_frame(void);

int is_in_nursery(void* ptr) REQUIRES(thread_table_mutex);
intptr_t forward(intptr_t val) REQUIRES(thread_table_mutex);
void scheme_enter_blocking_call(void);
void scheme_exit_blocking_call(void);
void scheme_collect_garbage(void);
void scheme_collect_garbage_major(void) REQUIRES(thread_table_mutex);
void scheme_nursery_oom(void);
int is_heap_ptr(intptr_t val);
int is_char(intptr_t val);
void register_thread(thread_t* t);
void deregister_thread(thread_t* t);
void scheme_remembered_set_overflow(intptr_t* slot);
void fprint_value(FILE* out, intptr_t val);
void print_value(intptr_t val);
void scheme_error_begin(intptr_t msg);
void scheme_error_end(intptr_t vals);
intptr_t call_scheme_procedure(intptr_t proc_val);

// Global runtime flags & memory trackers
extern int gc_verbose;
extern int gc_validate;
extern int gc_poison;
extern uint64_t gc_cycle_count;

extern uint8_t* old_gen_active_start;
extern uint8_t* old_gen_active_free;
extern uint8_t* old_gen_active_end;
extern uint8_t* old_gen_inactive_start;
extern uint8_t* old_gen_inactive_end;
extern uint64_t old_gen_size;
extern uint64_t old_gen_max_size;
extern uint8_t* old_gen_space1;

extern uint64_t* dynamic_so_stackmaps[MAX_DYNAMIC_SO];
extern uint64_t* dynamic_so_closure_maps[MAX_DYNAMIC_SO];
extern intptr_t** dynamic_so_global_roots[MAX_DYNAMIC_SO];
extern void* dynamic_so_text_start[MAX_DYNAMIC_SO];
extern void* dynamic_so_text_end[MAX_DYNAMIC_SO];
extern int dynamic_so_sorted[MAX_DYNAMIC_SO];
extern volatile uint64_t dynamic_so_epoch;
extern int dynamic_so_count;

extern uint64_t scheme_stackmaps[];
extern __thread thread_t* current_thread_descriptor;
#define r15 (current_thread_descriptor->nursery_free)
#define r14 (current_thread_descriptor->nursery_end_effective)
extern __thread void* scheme_stack_bottom;
extern intptr_t scheme_entry_frame_size;
extern __thread uint8_t* nursery_start;
extern __thread uint8_t* nursery_end;
extern __thread uint8_t* nursery_end_effective;
extern __thread int in_c_runtime;
extern __thread int gc_pending;
extern __thread intptr_t** remembered_set;
extern __thread intptr_t remembered_set_count;
extern __thread intptr_t remembered_set_capacity;

static inline int is_in_current_nursery(void* ptr) {
    return (uint8_t*)ptr >= nursery_start && (uint8_t*)ptr < nursery_end;
}

#define SCHEME_FIXNUM_VAL(n) (((intptr_t)(n)) * 8)

extern int global_argc;
extern char** global_argv;
extern volatile int old_gen_resize_pending;
extern __thread intptr_t* volatile active_syscall_buffer;

#endif // RUNTIME_H

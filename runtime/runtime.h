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

// Global register variables for garbage collection/allocation tracking
register uint8_t* r15 asm("r15");
register uint8_t* r14 asm("r14");

// Heap tagging layouts
#define HEAP_PTR_TAG        1
#define HEAP_PTR_MASK       7
#define CHAR_TAG            2
#define CHAR_MASK           7

// Heap object header layout (post 4-bit tag migration)
#define HEAP_TYPE_SHIFT     4
#define HEAP_TYPE_MASK      15
#define GET_PAYLOAD_SIZE(header) (((header) >> HEAP_TYPE_SHIFT) & 0xFFFFFFFFULL)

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

// Scheme immediate values
#define SCHEME_FALSE_VAL   ((intptr_t)0x2F) // 47:  #f
#define SCHEME_TRUE_VAL    ((intptr_t)0x6F) // 111: #t
#define SCHEME_NIL_VAL     ((intptr_t)0x13) // 19:  '()
#define SCHEME_VOID_VAL    ((intptr_t)0x4F) // 79:  #<void>
#define SCHEME_EOF_VAL     ((intptr_t)0x3F) // 63:  #<eof>
#define SCHEME_FLONUM_HDR  ((uint64_t)134)  // (8 << 4) | TYPE_FLONUM = 128 + 6 = 134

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
    uint64_t bytes_promoted_this_cycle;
    int consecutive_high_promotions;
    uint64_t last_seen_gc_cycle;
    intptr_t c_saved_rbx;
    intptr_t c_saved_r12;
    intptr_t c_saved_r13;
    int blocking_call_depth;
} thread_t;

_Static_assert(offsetof(thread_t, last_scheme_rbp) == 96, "thread_t.last_scheme_rbp offset must be 96");
_Static_assert(offsetof(thread_t, saved_rbx) == 128, "thread_t.saved_rbx offset must be 128");
_Static_assert(offsetof(thread_t, saved_r12) == 136, "thread_t.saved_r12 offset must be 136");
_Static_assert(offsetof(thread_t, saved_r13) == 144, "thread_t.saved_r13 offset must be 144");
_Static_assert(offsetof(thread_t, blocking_c_call_return_address) == 152, "thread_t.blocking_c_call_return_address offset must be 152");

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

// Forward declarations
int is_in_nursery(void* ptr);
intptr_t forward(intptr_t val);
void scheme_enter_blocking_call(void);
void scheme_exit_blocking_call(void);
void scheme_collect_garbage(void);
void scheme_collect_garbage_major(void);
int is_heap_ptr(intptr_t val);
int is_char(intptr_t val);
void register_thread(thread_t* t);
void deregister_thread(thread_t* t);
void scheme_remembered_set_overflow(intptr_t* slot);
void print_value(intptr_t val);
intptr_t call_scheme_procedure(intptr_t proc_val);

// Global runtime flags & memory trackers
extern int gc_verbose;
extern int gc_validate;
extern int gc_poison;
extern uint64_t gc_cycle_count;

extern int active_thread_count;
extern thread_t* active_threads[MAX_THREADS];
extern pthread_mutex_t thread_table_mutex;

extern uint8_t* old_gen_active_start;
extern uint8_t* old_gen_active_free;
extern uint8_t* old_gen_active_end;
extern uint8_t* old_gen_inactive_start;
extern uint8_t* old_gen_inactive_end;
extern uint64_t old_gen_size;
extern uint64_t old_gen_max_size;
extern uint8_t* old_gen_space1;
extern uint8_t* old_gen_space2;

extern uint64_t* dynamic_so_stackmaps[MAX_DYNAMIC_SO];
extern int dynamic_so_count;

extern uint64_t scheme_stackmaps[];
extern __thread thread_t* current_thread_descriptor;
extern __thread void* scheme_stack_bottom;
extern __thread uint8_t* nursery_start;
extern __thread uint8_t* nursery_end;
extern __thread uint8_t* nursery_end_effective;
extern __thread int in_c_runtime;
extern __thread int gc_pending;
extern __thread intptr_t** remembered_set;
extern __thread intptr_t remembered_set_count;
extern __thread intptr_t remembered_set_capacity;

extern int global_argc;
extern char** global_argv;
extern volatile int old_gen_resize_pending;
extern __thread intptr_t* volatile active_syscall_buffer;

#endif // RUNTIME_H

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

// Forward declarations
int is_in_nursery(void* ptr);
intptr_t forward(intptr_t val);
void scheme_enter_blocking_call();
void scheme_exit_blocking_call();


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
} thread_t;



static void refresh_nursery_registers(thread_t* self);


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
#define TYPE_DOWNWARD_CONTINUATION 14

// Extern metadata and frame trackers
extern intptr_t scheme_entry(void* nursery_start, void* nursery_end);
extern uint64_t scheme_stackmaps[];
extern intptr_t* scheme_global_roots[];
__thread void* scheme_stack_bottom = NULL;
intptr_t scheme_entry_frame_size = 0;
void scheme_collect_garbage(void);
void scheme_collect_garbage_major(void);
int is_heap_ptr(intptr_t val);
int is_char(intptr_t val);

// Thread-local flags and descriptors
__thread thread_t* current_thread_descriptor = NULL;
__thread int in_c_runtime = 0;
__thread int gc_pending = 0;
__thread intptr_t* volatile active_syscall_buffer = NULL;

// Generational Heap structures (Nursery + Two-space Old Generation)
__thread uint8_t* nursery_start = NULL;
__thread uint8_t* nursery_end = NULL;
__thread uint8_t* nursery_end_effective = NULL;

uint8_t* old_gen_space1 = NULL;
uint8_t* old_gen_space2 = NULL;
uint64_t old_gen_size = 0;


uint8_t* old_gen_active_start = NULL;
uint8_t* old_gen_active_free = NULL;
uint8_t* old_gen_active_end = NULL;

uint8_t* old_gen_inactive_start = NULL;
uint8_t* old_gen_inactive_end = NULL;

// Remembered set for write barriers (Option B)
__thread intptr_t** remembered_set = NULL;
__thread intptr_t remembered_set_count = 0;
__thread intptr_t remembered_set_capacity = 1048576; // 1M entries default

void scheme_remembered_set_overflow() {
    fprintf(stderr, "Fatal: Remembered set overflow! capacity = %ld\n", (long)remembered_set_capacity);
    exit(1);
}

int global_argc = 0;
char** global_argv = NULL;

#define MAX_THREADS 128
thread_t* active_threads[MAX_THREADS];
int active_thread_count = 0;
thread_t main_thread;
pthread_mutex_t thread_table_mutex;

sem_t suspend_ack_sem;
pthread_mutex_t resume_mutex = PTHREAD_MUTEX_INITIALIZER;
pthread_cond_t resume_cond = PTHREAD_COND_INITIALIZER;
int consecutive_high_old_gen_majors = 0;
volatile int old_gen_resize_pending = 0;
volatile int gc_in_progress = 0;
uint64_t gc_cycle_count = 0;
volatile int gc_debug = -1;


void register_thread(thread_t* t) {
    scheme_enter_blocking_call();
    pthread_mutex_lock(&thread_table_mutex);
    if (active_thread_count >= MAX_THREADS) {
        fprintf(stderr, "Fatal Error: Maximum thread limit exceeded!\n");
        exit(1);
    }
    active_threads[active_thread_count++] = t;
    pthread_mutex_unlock(&thread_table_mutex);
    scheme_exit_blocking_call();
}

void deregister_thread(thread_t* t) {
    scheme_enter_blocking_call();
    pthread_mutex_lock(&thread_table_mutex);
    int found = -1;
    for (int i = 0; i < active_thread_count; i++) {
        if (active_threads[i] == t) {
            found = i;
            break;
        }
    }
    if (found != -1) {
        for (int i = found; i < active_thread_count - 1; i++) {
            active_threads[i] = active_threads[i + 1];
        }
        active_thread_count--;
    }
    pthread_mutex_unlock(&thread_table_mutex);
    scheme_exit_blocking_call();
}
void sigsegv_handler(int sig, siginfo_t* info, void* context) {
    ucontext_t* uc = (ucontext_t*)context;
    void* crashed_rbp = (void*)uc->uc_mcontext.gregs[REG_RBP];
    void* crashed_rsp = (void*)uc->uc_mcontext.gregs[REG_RSP];
    void* crashed_rip = (void*)uc->uc_mcontext.gregs[REG_RIP];

    fprintf(stderr, "\n========================================\n");
    fprintf(stderr, "FATAL: Segmentation Fault Intercepted!\n");
    fprintf(stderr, "Fault Address: %p\n", info->si_addr);
    fprintf(stderr, "Fault Instruction (RIP): %p\n", crashed_rip);
    fprintf(stderr, "Crashed RBP: %p, RSP: %p\n", crashed_rbp, crashed_rsp);
    fprintf(stderr, "========================================\n");
    extern void scheme_trigger_stackmap_dump_explicit(void* rbp_val, void* rsp_val);
    scheme_trigger_stackmap_dump_explicit(crashed_rbp, crashed_rsp);
    fprintf(stderr, "========================================\n");
    signal(SIGSEGV, SIG_DFL);
    raise(SIGSEGV);
}

void sigusr1_handler(int sig, siginfo_t* info, void* context) {
    thread_t* self = current_thread_descriptor;
    if (!self) return;
    if (self->state != THREAD_RUNNING && self->state != THREAD_SUSPEND_PENDING) return;
    
    self->state = THREAD_SUSPEND_PENDING;
    gc_pending = 1;
}

__attribute__((noinline)) void check_gc_pending() {
    thread_t* self = current_thread_descriptor;
    if (!self) return;
    
    pthread_mutex_lock(&resume_mutex);
    if (gc_pending || self->state == THREAD_SUSPEND_PENDING) {
        gc_pending = 0;
        self->state = THREAD_SUSPENDED;
        
        // Capture register context
        void* rbp_val;
        void* rsp_val;
        asm("movq %%rbp, %0" : "=r"(rbp_val));
        asm("movq %%rsp, %0" : "=r"(rsp_val));
        self->saved_rbp = rbp_val;
        self->saved_rsp = rsp_val;
        
        sem_post(&suspend_ack_sem);
        
        while (self->state == THREAD_SUSPENDED) {
            pthread_cond_wait(&resume_cond, &resume_mutex);
        }
        pthread_mutex_unlock(&resume_mutex);

        refresh_nursery_registers(self);
        self->last_seen_gc_cycle = gc_cycle_count;
    } else {
        pthread_mutex_unlock(&resume_mutex);
    }
}

__attribute__((noinline)) void scheme_enter_blocking_call() {
    thread_t* self = current_thread_descriptor;
    if (!self) return;
    
    // Capture register context for GC stack walking
    void* rbp_val;
    void* rsp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    asm("movq %%rsp, %0" : "=r"(rsp_val));
    self->saved_rbp = rbp_val;
    self->saved_rsp = rsp_val;
    
    while (1) {
        thread_state_t expected = THREAD_RUNNING;
        if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_BLOCKED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
            break;
        }
        if (expected == THREAD_SUSPEND_PENDING) {
            if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_BLOCKED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
                sem_post(&suspend_ack_sem);
                break;
            }
        } else if (expected == THREAD_SUSPENDED) {
            if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_BLOCKED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
                sem_post(&suspend_ack_sem);
                break;
            }
        } else if (expected == THREAD_BLOCKED) {
            break;
        }
    }
}

__attribute__((noinline)) void scheme_exit_blocking_call() {
    thread_t* self = current_thread_descriptor;
    if (!self) return;
    
    pthread_mutex_lock(&resume_mutex);
    while (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
        thread_state_t expected = THREAD_SUSPEND_PENDING;
        if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_BLOCKED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
            sem_post(&suspend_ack_sem);
        }
        pthread_cond_wait(&resume_cond, &resume_mutex);
    }
    __atomic_store_n(&self->state, THREAD_RUNNING, __ATOMIC_SEQ_CST);
    
    // Clear saved context
    self->saved_rbp = NULL;
    self->saved_rsp = NULL;
    
    // Clear stale gc_pending flags to prevent self-suspension after GC completes
    gc_pending = 0;
    
    pthread_mutex_unlock(&resume_mutex);

    if (self->last_seen_gc_cycle != gc_cycle_count) {
        refresh_nursery_registers(self);
        self->last_seen_gc_cycle = gc_cycle_count;
    }
}

void suspend_all_threads() {
    __atomic_store_n(&gc_in_progress, 1, __ATOMIC_SEQ_CST);
    
    pthread_mutex_lock(&thread_table_mutex);
    int targets = 0;
    thread_t* self = current_thread_descriptor;
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t != self && t->initialized) {
            thread_state_t expected = THREAD_RUNNING;
            if (__atomic_compare_exchange_n(&t->state, &expected, THREAD_SUSPEND_PENDING, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
                pthread_kill(t->sys_thread, SIGUSR1);
                targets++;
            } else if (expected == THREAD_SUSPEND_PENDING) {
                targets++;
            }
        }
    }
    
    for (int i = 0; i < targets; i++) {
        sem_wait(&suspend_ack_sem);
    }
}

void resume_all_threads() {
    pthread_mutex_lock(&resume_mutex);
    __atomic_store_n(&gc_in_progress, 0, __ATOMIC_SEQ_CST);
    
    thread_t* self = current_thread_descriptor;
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t != self && t->initialized && t->state == THREAD_SUSPENDED) {
            t->state = THREAD_RUNNING;
        }
    }
    pthread_mutex_unlock(&thread_table_mutex);
    
    pthread_cond_broadcast(&resume_cond);
    pthread_mutex_unlock(&resume_mutex);
}


#include <string.h>
#include <errno.h>

#define MAX_DYNAMIC_SYMBOLS 8388608
char* dynamic_symbols[MAX_DYNAMIC_SYMBOLS];
int dynamic_symbols_count = 0;

#define MAX_DYNAMIC_SO 1024
uint64_t* dynamic_so_stackmaps[MAX_DYNAMIC_SO];
uint64_t* dynamic_so_closure_maps[MAX_DYNAMIC_SO];
int dynamic_so_count = 0;

typedef struct symbol_entry {
    const char* name;
    intptr_t symbol_val;
    struct symbol_entry* next;
} symbol_entry_t;

#define HASH_TABLE_SIZE 131072
symbol_entry_t* symbol_hash_table[HASH_TABLE_SIZE];
static int hash_table_initialized = 0;
int static_symbol_count = 0;

uint32_t djb2_hash(const char* str) {
    uint32_t hash = 5381;
    int c;
    while ((c = (unsigned char)*str++)) {
        hash = ((hash << 5) + hash) + c;
    }
    return hash;
}

void initialize_symbol_hash_table() {
    extern const char* symbol_names[];
    for (int i = 0; symbol_names[i] != NULL; i++) {
        intptr_t val = (intptr_t)((i << 8) | 0x1F);
        const char* name = symbol_names[i];
        uint32_t h = djb2_hash(name) & (HASH_TABLE_SIZE - 1);
        
        symbol_entry_t* entry = malloc(sizeof(symbol_entry_t));
        entry->name = name;
        entry->symbol_val = val;
        entry->next = symbol_hash_table[h];
        symbol_hash_table[h] = entry;
        static_symbol_count++;
    }
    hash_table_initialized = 1;
}

void scheme_arity_error(intptr_t expected, intptr_t got) {
    fprintf(stderr, "Runtime Error: Arity mismatch. Expected at least %ld, got %ld.\n", expected, got);
    exit(1);
}

intptr_t get_symbol(const char* name) {
    if (!hash_table_initialized) {
        initialize_symbol_hash_table();
    }
    
    uint32_t h = djb2_hash(name) & (HASH_TABLE_SIZE - 1);
    symbol_entry_t* curr = symbol_hash_table[h];
    while (curr != NULL) {
        if (strcmp(curr->name, name) == 0) {
            return curr->symbol_val;
        }
        curr = curr->next;
    }
    
    if (dynamic_symbols_count >= MAX_DYNAMIC_SYMBOLS) {
        fprintf(stderr, "Fatal: Dynamic symbol table overflow!\n");
        exit(1);
    }
    char* name_copy = strdup(name);
    dynamic_symbols[dynamic_symbols_count] = name_copy;
    intptr_t val = (intptr_t)(((static_symbol_count + dynamic_symbols_count) << 8) | 0x1F);
    dynamic_symbols_count++;
    
    symbol_entry_t* entry = malloc(sizeof(symbol_entry_t));
    entry->name = name_copy;
    entry->symbol_val = val;
    entry->next = symbol_hash_table[h];
    symbol_hash_table[h] = entry;
    
    return val;
}

intptr_t allocate_pair(intptr_t car, intptr_t cdr) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        fprintf(stderr, "Fatal: Nursery overflow in C reader! Run with larger nursery.\n");
        exit(1);
    }
    *(uint64_t*)free_ptr = (uint64_t)((16ULL << HEAP_TYPE_SHIFT) | TYPE_PAIR);
    *(intptr_t*)(free_ptr + 8) = car;
    *(intptr_t*)(free_ptr + 16) = cdr;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 24;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t allocate_string(const char* str) {
    uint8_t* free_ptr = r15;
    
    int len = strlen(str);
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    if (free_ptr + total_bytes > nursery_end) {
        fprintf(stderr, "Fatal: Nursery overflow in C reader allocating string! Run with larger nursery.\n");
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)len << HEAP_TYPE_SHIFT) | TYPE_STRING);
    
    memset(free_ptr + 8, 0, aligned_len);
    strcpy((char*)(free_ptr + 8), str);
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}




intptr_t scheme_string_append(intptr_t str1_val, intptr_t str2_val) {
    uint64_t header1 = *(uint64_t*)(str1_val - 9);
    uint64_t header2 = *(uint64_t*)(str2_val - 9);
    int len1 = GET_PAYLOAD_SIZE(header1);
    int len2 = GET_PAYLOAD_SIZE(header2);
    
    int total_len = len1 + len2;
    int aligned_len = ((total_len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    uint8_t* free_ptr = r15;
    if (free_ptr + total_bytes > nursery_end) {
        fprintf(stderr, "Fatal: Nursery overflow in string-append!\n");
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)total_len << HEAP_TYPE_SHIFT) | TYPE_STRING);
    uint8_t* dest = free_ptr + 8;
    
    memcpy(dest, (const void*)(str1_val - 1), len1);
    memcpy(dest + len1, (const void*)(str2_val - 1), len2);
    dest[total_len] = '\0';
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)dest | HEAP_PTR_TAG;
}

intptr_t scheme_code_to_string(intptr_t code_val) {
    long code = code_val >> 3;
    uint8_t* free_ptr = r15;
    int len = 1;
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    if (free_ptr + total_bytes > nursery_end) {
        fprintf(stderr, "Fatal: Nursery overflow in scheme_code_to_string!\n");
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)len << HEAP_TYPE_SHIFT) | TYPE_STRING);
    free_ptr[8] = (char)code;
    free_ptr[9] = '\0';
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_bytevector_slice_to_string(intptr_t bv_val, intptr_t start_val, intptr_t end_val) {
    if ((bv_val & 7) != HEAP_PTR_TAG) {
        fprintf(stderr, "Fatal: scheme_bytevector_slice_to_string expects heap pointer\n");
        exit(1);
    }
    uint8_t* free_ptr = r15;
    uint8_t* bv = (uint8_t*)(bv_val - 1);
    intptr_t start = start_val >> 3;
    intptr_t end = end_val >> 3;
    int len = end - start;
    if (len < 0) len = 0;
    
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        bv = (uint8_t*)(bv_val - 1);
        if (free_ptr + total_bytes > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in bytevector-slice->string!\n");
            exit(1);
        }
    }
    
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)len << HEAP_TYPE_SHIFT) | TYPE_STRING);
    memset(free_ptr + 8, 0, aligned_len);
    memcpy(free_ptr + 8, bv + start, len);
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}



intptr_t scheme_make_vector(intptr_t size, intptr_t init_val, uint64_t asid) {
    uint8_t* free_ptr = r15;
    intptr_t element_count = size >> 3;
    intptr_t payload_bytes = element_count * 8;
    intptr_t total_bytes = 8 + payload_bytes;
    
    if (free_ptr + total_bytes > r14) {
        fprintf(stderr, "Fatal: Nursery overflow allocating vector of size %ld!\n", (long)element_count);
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)((payload_bytes << HEAP_TYPE_SHIFT) | TYPE_VECTOR | (asid << 36));
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    for (intptr_t i = 0; i < element_count; i++) {
        payload[i] = init_val;
    }
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t scheme_allocate_raw_oldgen_object(intptr_t type, intptr_t size_val, intptr_t asid) {
    long payload_bytes = size_val;
    long total_bytes = payload_bytes + 8;

    scheme_enter_blocking_call();
    pthread_mutex_lock(&thread_table_mutex);

    if (old_gen_active_free + total_bytes > old_gen_active_end) {
        scheme_collect_garbage_major();
        if (old_gen_active_free + total_bytes > old_gen_active_end) {
            fprintf(stderr, "[GC] Direct Old Gen allocation failed after Major GC. Forcing immediate Old Gen resize...\n");
            old_gen_resize_pending = 1;
            scheme_collect_garbage_major();
            if (old_gen_active_free + total_bytes > old_gen_active_end) {
                fprintf(stderr, "Fatal Error: Out of memory (Old Gen space too small for direct allocation of %ld bytes even after forced resizing).\n", total_bytes);
                exit(1);
            }
        }
    }

    uint8_t* free_ptr = old_gen_active_free;
    old_gen_active_free += total_bytes;

    pthread_mutex_unlock(&thread_table_mutex);
    scheme_exit_blocking_call();

    *(uint64_t*)free_ptr = (uint64_t)((payload_bytes << HEAP_TYPE_SHIFT) | ((uint64_t)asid << 36) | type);

    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    long words = payload_bytes / 8;
    for (long i = 0; i < words; i++) {
        payload[i] = 47; // #f
    }

    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_make_bytevector(intptr_t size, intptr_t init_val, uint64_t asid) {
    uint8_t* free_ptr = r15;
    intptr_t byte_count = size >> 3;
    intptr_t aligned_bytes = (byte_count + 7) & ~7;
    intptr_t total_bytes = 8 + aligned_bytes;
    
    if (free_ptr + total_bytes > r14) {
        fprintf(stderr, "Fatal: Nursery overflow allocating bytevector of size %ld!\n", (long)byte_count);
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)((byte_count << HEAP_TYPE_SHIFT) | TYPE_BYTEVECTOR | (asid << 36));
    uint8_t* payload = free_ptr + 8;
    uint8_t raw_byte = (uint8_t)(init_val >> 3);
    memset(payload, raw_byte, aligned_bytes);
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t allocate_flonum(double val, uint64_t asid) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 16 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 16 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow allocating flonum after GC!\n");
            exit(1);
        }
    }
    *(uint64_t*)free_ptr = (8ULL << HEAP_TYPE_SHIFT) | TYPE_FLONUM | (asid << 36);
    *(double*)(free_ptr + 8) = val;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 16;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t scheme_current_second(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_REALTIME, &ts) != 0) {
        return allocate_flonum(0.0, 0);
    }
    return allocate_flonum(ts.tv_sec + (double)ts.tv_nsec / 1000000000.0, 0);
}

intptr_t scheme_current_jiffy(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    int64_t jiffies = (int64_t)ts.tv_sec * 1000000 + (int64_t)ts.tv_nsec / 1000;
    return (jiffies << 4);
}



intptr_t scheme_quotient(intptr_t x, intptr_t y) {
    long a = x >> 3;
    long b = y >> 3;
    if (b == 0) {
        fprintf(stderr, "Error: division by zero in quotient\n");
        exit(1);
    }
    return (intptr_t)((a / b) << 3);
}

intptr_t scheme_remainder(intptr_t x, intptr_t y) {
    long a = x >> 3;
    long b = y >> 3;
    if (b == 0) {
        fprintf(stderr, "Error: division by zero in remainder\n");
        exit(1);
    }
    return (intptr_t)((a % b) << 3);
}

intptr_t scheme_modulo(intptr_t x, intptr_t y) {
    long a = x >> 3;
    long b = y >> 3;
    if (b == 0) {
        fprintf(stderr, "Error: division by zero in modulo\n");
        exit(1);
    }
    long r = a % b;
    if (r != 0 && ((a < 0) ^ (b < 0))) {
        r += b;
    }
    return (intptr_t)(r << 3);
}
intptr_t scheme_bitwise_and(intptr_t a, intptr_t b) {
    if ((a & 7) != 0 || (b & 7) != 0) {
        fprintf(stderr, "Error: bitwise-and expects fixnums\n");
        exit(1);
    }
    return a & b;
}

intptr_t scheme_bitwise_or(intptr_t a, intptr_t b) {
    if ((a & 7) != 0 || (b & 7) != 0) {
        fprintf(stderr, "Error: bitwise-or expects fixnums\n");
        exit(1);
    }
    return a | b;
}

intptr_t scheme_bitwise_xor(intptr_t a, intptr_t b) {
    if ((a & 7) != 0 || (b & 7) != 0) {
        fprintf(stderr, "Error: bitwise-xor expects fixnums\n");
        exit(1);
    }
    return a ^ b;
}

intptr_t scheme_bitwise_not(intptr_t a) {
    if ((a & 7) != 0) {
        fprintf(stderr, "Error: bitwise-not expects fixnum\n");
        exit(1);
    }
    long val = a >> 3;
    return (intptr_t)((~val) << 3);
}

intptr_t scheme_arithmetic_shift(intptr_t a, intptr_t b) {
    if ((a & 7) != 0 || (b & 7) != 0) {
        fprintf(stderr, "Error: arithmetic-shift expects fixnums\n");
        exit(1);
    }
    long val = a >> 3;
    long shift = b >> 3;
    if (shift >= 0) {
        if (shift >= 64) return 0;
        return (intptr_t)((val << shift) << 3);
    } else {
        long rshift = -shift;
        if (rshift >= 64) {
            return (val < 0) ? (-1 << 3) : 0;
        }
        return (intptr_t)((val >> rshift) << 3);
    }
}


intptr_t scheme_sin(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(sin(val), 0);
        }
    }
    fprintf(stderr, "Error: sin expects flonum\n");
    exit(1);
}

intptr_t scheme_cos(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(cos(val), 0);
        }
    }
    fprintf(stderr, "Error: cos expects flonum\n");
    exit(1);
}

intptr_t scheme_tan(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(tan(val), 0);
        }
    }
    fprintf(stderr, "Error: tan expects flonum\n");
    exit(1);
}

intptr_t scheme_asin(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(asin(val), 0);
        }
    }
    fprintf(stderr, "Error: asin expects flonum\n");
    exit(1);
}

intptr_t scheme_acos(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(acos(val), 0);
        }
    }
    fprintf(stderr, "Error: acos expects flonum\n");
    exit(1);
}

intptr_t scheme_atan(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(atan(val), 0);
        }
    }
    fprintf(stderr, "Error: atan expects flonum\n");
    exit(1);
}

intptr_t scheme_atan2(intptr_t y, intptr_t x) {
    double dy = 0.0;
    double dx = 0.0;
    if ((y & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(y - 1) - 8);
        if ((header & 15) == 6) dy = *(double*)(y - 1);
    } else if ((y & 7) == 0) {
        dy = (double)(y >> 3);
    }
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) dx = *(double*)(x - 1);
    } else if ((x & 7) == 0) {
        dx = (double)(x >> 3);
    }
    return allocate_flonum(atan2(dy, dx), 0);
}

intptr_t scheme_log(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(log(val), 0);
        }
    }
    fprintf(stderr, "Error: log expects flonum\n");
    exit(1);
}

intptr_t scheme_exp(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(exp(val), 0);
        }
    }
    fprintf(stderr, "Error: exp expects flonum\n");
    exit(1);
}

intptr_t scheme_sqrt(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(sqrt(val), 0);
        }
    }
    fprintf(stderr, "Error: sqrt expects flonum\n");
    exit(1);
}

intptr_t scheme_nan_p(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return isnan(val) ? 0x6F : 0x2F;
        }
    }
    return 0x2F;
}

intptr_t scheme_infinite_p(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return isinf(val) ? 0x6F : 0x2F;
        }
    }
    return 0x2F;
}

intptr_t scheme_finite_p(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return isfinite(val) ? 0x6F : 0x2F;
        }
    }
    return 0x6F; // Exact integers are finite
}

intptr_t scheme_flonum_p(intptr_t x) {
    if ((x & 7) == 1) {
        uint8_t* ptr = (uint8_t*)(x - 1);
        uint64_t header = *(uint64_t*)(ptr - 8);
        if ((header & 15) == 6) {
            return 0x6F; // #t
        }
    }
    return 0x2F; // #f
}

intptr_t scheme_integer_to_flonum(intptr_t x) {
    long val = x >> 3;
    return allocate_flonum((double)val, 0);
}

intptr_t scheme_flonum_to_integer(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return (intptr_t)((long)val << 3);
        }
    }
    fprintf(stderr, "Error: flonum->integer expects flonum\n");
    exit(1);
}


intptr_t scheme_command_line() {
    intptr_t head = 19; // '()
    for (int i = global_argc - 1; i >= 0; i--) {
        intptr_t str_val = allocate_string(global_argv[i]);
        head = allocate_pair(str_val, head);
    }
    return head;
}

intptr_t scheme_get_environment_variable(intptr_t key_string_ptr) {
    char* key = (char*)(key_string_ptr & ~7);
    char* val = getenv(key);
    if (val == NULL) {
        return 47; // #f
    }
    return allocate_string(val);
}

intptr_t scheme_file_exists(intptr_t filename_ptr) {
    char* filename = (char*)(filename_ptr & ~7);
    if (access(filename, F_OK) == 0) {
        return 111; // #t
    }
    return 47; // #f
}

intptr_t scheme_delete_file(intptr_t filename_ptr) {
    char* filename = (char*)(filename_ptr & ~7);
    if (unlink(filename) == 0) {
        return 111; // #t
    }
    return 47; // #f
}


intptr_t scheme_gensym() {
    static int gensym_counter = 0;
    char buf[64];
    sprintf(buf, "g%d", gensym_counter++);
    return get_symbol(buf);
}

const char* get_symbol_name(intptr_t sym) {
    if ((sym & 0x1F) != 0x1F) {
        return "?invalid-symbol?";
    }
    uintptr_t id = (uintptr_t)sym >> 8;
    extern const char* symbol_names[];
    static int cached_static_count = -1;
    if (cached_static_count < 0) {
        int count = 0;
        while (symbol_names[count] != NULL) {
            count++;
        }
        cached_static_count = count;
    }
    if (id < (uintptr_t)cached_static_count) {
        return symbol_names[id];
    } else {
        uintptr_t dyn_idx = id - (uintptr_t)cached_static_count;
        if (dyn_idx < (uintptr_t)dynamic_symbols_count && dynamic_symbols[dyn_idx] != NULL) {
            return dynamic_symbols[dyn_idx];
        }
        return "?unknown-symbol?";
    }
}

intptr_t scheme_symbol_to_string(intptr_t sym) {
    const char* name = get_symbol_name(sym);
    int len = strlen(name);
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    if (r15 + total_bytes > nursery_end) {
        fprintf(stderr, "Fatal: Nursery overflow in scheme_symbol_to_string!\n");
        exit(1);
    }
    
    uint64_t* str_obj = (uint64_t*)r15;
    uint64_t header = ((uint64_t)len << HEAP_TYPE_SHIFT) | TYPE_STRING;
    str_obj[0] = header;
    char* dest = (char*)&str_obj[1];
    memset(dest, 0, aligned_len);
    strcpy(dest, name);
    
    intptr_t res = (intptr_t)dest | HEAP_PTR_TAG;
    r15 += total_bytes;
    return res;
}

intptr_t scheme_string_to_symbol(intptr_t str) {
    const char* s = (const char*)(str - 1);
    return get_symbol(s);
}

intptr_t scheme_symbol_hash(intptr_t sym) {
    uint64_t val = (uint64_t)sym;
    val = (val ^ (val >> 30)) * 0xbf58476d1ce4e5b9ULL;
    val = (val ^ (val >> 27)) * 0x94d049bb133111ebULL;
    val = val ^ (val >> 31);
    uint64_t tagged_int = ((val & 0x1FFFFFFFFFFFFFFFULL) << 3) | 0;
    return (intptr_t)tagged_int;
}

intptr_t scheme_string_length(intptr_t str) {
    uint64_t header = *(uint64_t*)(str - 9);
    uint64_t len = GET_PAYLOAD_SIZE(header);
    return (intptr_t)(len << 3);
}

intptr_t scheme_string_ref_int(intptr_t str, intptr_t k) {
    const char* s = (const char*)(str - 1);
    int index = k >> 3;
    uint64_t header = *(uint64_t*)(str - 9);
    uint64_t len = GET_PAYLOAD_SIZE(header);
    if (index < 0 || index >= len) {
        fprintf(stderr, "Fatal: string-ref index %d out of bounds (len %ld)\n", index, (long)len);
        exit(1);
    }
    return (intptr_t)((uint8_t)s[index] << 3);
}

intptr_t scheme_string_set_int(intptr_t str, intptr_t k, intptr_t char_code) {
    char* s = (char*)(str - 1);
    int index = k >> 3;
    char val = (char)(char_code >> 3);
    uint64_t header = *(uint64_t*)(str - 9);
    uint64_t len = GET_PAYLOAD_SIZE(header);
    if (index < 0 || index >= len) {
        fprintf(stderr, "Fatal: string-set! index %d out of bounds (len %ld)\n", index, (long)len);
        exit(1);
    }
    s[index] = val;
    return 19; // void
}

intptr_t scheme_write_char_int(intptr_t code) {
    char c = (char)(code >> 3);
    putchar(c);
    return 47; // #f
}



intptr_t scheme_sys_open(intptr_t path_str, intptr_t flags, intptr_t mode) {
    if ((path_str & 7) != 1) return -1 << 3;
    uint64_t* hdr = (uint64_t*)((uint8_t*)(path_str - 1) - 8);
    if ((*hdr & 15) != 2) return -1 << 3;
    const char* path = (const char*)(path_str - 1);
    char* path_copy = strdup(path);
    
    int c_flags = flags >> 3;
    int c_mode = mode >> 3;
    scheme_enter_blocking_call();
    int fd = open(path_copy, c_flags, c_mode);
    scheme_exit_blocking_call();
    free(path_copy);
    return (intptr_t)fd << 3;
}

intptr_t scheme_sys_read(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val) {
    int fd = fd_val >> 3;
    if ((bv_val & 7) != 1) return -1 << 3;
    uint64_t* hdr = (uint64_t*)((uint8_t*)(bv_val - 1) - 8);
    if ((*hdr & 15) != 5) return -1 << 3;
    
    int offset = offset_val >> 3;
    int count = count_val >> 3;
    
    uint8_t* temp_buf = malloc(count);
    if (!temp_buf) {
        fprintf(stderr, "Fatal: Out of memory in sys_read temp buffer!\n");
        exit(1);
    }
    
    active_syscall_buffer = &bv_val;
    
    scheme_enter_blocking_call();
    int bytes_read = read(fd, temp_buf, count);
    scheme_exit_blocking_call();
    
    active_syscall_buffer = NULL;
    
    if (bytes_read > 0) {
        intptr_t updated_bv_val = *(volatile intptr_t*)&bv_val;
        uint8_t* bv_payload = (uint8_t*)(updated_bv_val - 1);
        memcpy(bv_payload + offset, temp_buf, bytes_read);
    }
    
    free(temp_buf);
    return (intptr_t)bytes_read << 3;
}

intptr_t scheme_sys_write(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val) {
    int fd = fd_val >> 3;
    if ((bv_val & 7) != 1) {
        fprintf(stderr, "scheme_sys_write error: bv_val tag is not 1 (got %ld)\n", bv_val & 7);
        return -1 << 3;
    }
    uint64_t* hdr = (uint64_t*)((uint8_t*)(bv_val - 1) - 8);
    if ((*hdr & 15) != 5) {
        fprintf(stderr, "scheme_sys_write error: bv_val type is not TYPE_BYTEVECTOR (got %ld)\n", *hdr & 15);
        return -1 << 3;
    }
    
    int offset = offset_val >> 3;
    int count = count_val >> 3;
    
    uint8_t* temp_buf = malloc(count);
    if (!temp_buf) {
        fprintf(stderr, "Fatal: Out of memory in sys_write temp buffer!\n");
        exit(1);
    }
    memcpy(temp_buf, (uint8_t*)(bv_val - 1) + offset, count);
    
    scheme_enter_blocking_call();
    int bytes_written = write(fd, temp_buf, count);
    scheme_exit_blocking_call();
    if (bytes_written < 0) {
        fprintf(stderr, "scheme_sys_write error: fd=%d offset=%d count=%d err=%s\n", fd, offset, count, strerror(errno));
    }
    
    free(temp_buf);
    return (intptr_t)bytes_written << 3;
}

intptr_t scheme_sys_close(intptr_t fd_val) {
    int fd = fd_val >> 3;
    scheme_enter_blocking_call();
    int res = close(fd);
    scheme_exit_blocking_call();
    return (intptr_t)res << 3;
}

void print_value(intptr_t val);

intptr_t scheme_string_equal(intptr_t s1, intptr_t s2) {
    if (s1 == s2) return 111; // #t
    if ((s1 & 7) != 1 || (s2 & 7) != 1) return 47; // #f
    uint64_t* h1 = (uint64_t*)((uint8_t*)(s1 - 1) - 8);
    uint64_t* h2 = (uint64_t*)((uint8_t*)(s2 - 1) - 8);
    if ((*h1 & 15) != 2 || (*h2 & 15) != 2) return 47; // not strings
    if (*h1 != *h2) return 47; // different lengths/types
    uint64_t len = *h1 >> 4;
    char* str1 = (char*)(s1 - 1);
    char* str2 = (char*)(s2 - 1);
    if (memcmp(str1, str2, len) == 0) return 111; // #t
    return 47; // #f
}

void scheme_display(intptr_t val) {
    print_value(val);
}

void print_value(intptr_t val) {
    if (val == 0x2F) {
        printf("#f");
    } else if (val == 0x6F) {
        printf("#t");
    } else if (val == 0x13) {
        printf("()");
    } else if (val == 63) {
        printf("#<eof>");
    } else if (is_char(val)) {
        intptr_t c = val >> 3;
        if (c == '\n') {
            printf("#\\newline");
        } else if (c == ' ') {
            printf("#\\space");
        } else if (c == '\t') {
            printf("#\\tab");
        } else if (c == '\r') {
            printf("#\\return");
        } else {
            printf("#\\%c", (char)c);
        }
    } else if ((val & HEAP_PTR_MASK) == 0) {
        printf("%ld", val >> 3);
    } else if ((val & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = *(uint64_t*)((uint8_t*)(val - HEAP_PTR_TAG) - 8);
        uint64_t type = header & HEAP_TYPE_MASK;
        if (type == TYPE_PAIR) {
            intptr_t* pair = (intptr_t*)(val - HEAP_PTR_TAG);
            printf("(");
            print_value(pair[0]);
            printf(" . ");
            print_value(pair[1]);
            printf(")");
        } else if (type == TYPE_STRING) {
            printf("%s", (char*)(val - HEAP_PTR_TAG));
        } else if (type == TYPE_VECTOR) {
            intptr_t* payload = (intptr_t*)(val - HEAP_PTR_TAG);
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);
            uint64_t element_count = payload_size / 8;
            printf("#(");
            for (uint64_t i = 0; i < element_count; i++) {
                print_value(payload[i]);
                if (i < element_count - 1) printf(" ");
            }
            printf(")");
        } else if (type == TYPE_BYTEVECTOR) {
            uint8_t* payload = (uint8_t*)(val - HEAP_PTR_TAG);
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);
            printf("#u8(");
            for (uint64_t i = 0; i < payload_size; i++) {
                printf("%d", payload[i]);
                if (i < payload_size - 1) printf(" ");
            }
            printf(")");
        } else if (type == TYPE_FLONUM) {
            double* ptr = (double*)(val - HEAP_PTR_TAG);
            printf("%g", *ptr);
        } else if (type == TYPE_RATIONAL) {
            intptr_t* payload = (intptr_t*)(val - HEAP_PTR_TAG);
            print_value(payload[0]);
            printf("/");
            print_value(payload[1]);
        } else if (type == TYPE_COMPLEX) {
            intptr_t* payload = (intptr_t*)(val - HEAP_PTR_TAG);
            print_value(payload[0]);
            intptr_t imag = payload[1];
            if ((imag & HEAP_PTR_MASK) == 0) {
                long imag_val = imag >> 3;
                if (imag_val >= 0) {
                    printf("+");
                }
            } else if ((imag & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
                uint64_t imag_header = *(uint64_t*)((uint8_t*)(imag - HEAP_PTR_TAG) - 8);
                if ((imag_header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
                    double imag_fl_val = *(double*)(imag - HEAP_PTR_TAG);
                    if (imag_fl_val >= 0.0) {
                        printf("+");
                    }
                }
            }
            print_value(imag);
            printf("i");
        } else {
            printf("#<procedure>");
        }
    } else if ((val & 0xFF) == 0x1F) {
        int id = val >> 8;
        extern const char* symbol_names[];
        int static_count = 0;
        for (int i = 0; symbol_names[i] != NULL; i++) {
            static_count++;
        }
        if (id < static_count) {
            printf("%s", symbol_names[id]);
        } else {
            printf("%s", dynamic_symbols[id - static_count]);
        }
    } else {
        printf("Unknown tagged value: %p", (void*)val);
    }
}

typedef struct {
    void* label;
    uint64_t local_count;
    uint64_t frame_size_in_words;
    uint64_t arg_count;
} stackmap_entry_t;

static stackmap_entry_t** sorted_stackmap_ptrs = NULL;
static uint64_t sorted_stackmap_count = 0;

static int compare_stackmap_ptrs(const void* a, const void* b) {
    const stackmap_entry_t* sm_a = *(const stackmap_entry_t**)a;
    const stackmap_entry_t* sm_b = *(const stackmap_entry_t**)b;
    if ((uintptr_t)sm_a->label < (uintptr_t)sm_b->label) return -1;
    if ((uintptr_t)sm_a->label > (uintptr_t)sm_b->label) return 1;
    return 0;
}

static inline void init_stackmap_index_if_needed(void) {
    if (__builtin_expect(!sorted_stackmap_ptrs, 0)) {
        uint64_t map_count = scheme_stackmaps[0];
        if (map_count > 0) {
            stackmap_entry_t* entries = (stackmap_entry_t*)&scheme_stackmaps[1];
            stackmap_entry_t** ptrs = (stackmap_entry_t**)malloc(map_count * sizeof(stackmap_entry_t*));
            for (uint64_t i = 0; i < map_count; i++) {
                ptrs[i] = &entries[i];
            }
            qsort(ptrs, map_count, sizeof(stackmap_entry_t*), compare_stackmap_ptrs);
            sorted_stackmap_count = map_count;
            sorted_stackmap_ptrs = ptrs;
        }
    }
}

#define SM_CACHE_SIZE 64
static __thread stackmap_entry_t* sm_cache[SM_CACHE_SIZE];

typedef struct {
    void* proc_addr;
    const char* orig_name;
} scheme_debug_symbol_entry_t;

extern const uint64_t scheme_debug_symbols_count __attribute__((weak));
extern const scheme_debug_symbol_entry_t scheme_debug_symbol_table[] __attribute__((weak));

const char* get_procedure_debug_name(void* ret_addr) {
    if (&scheme_debug_symbols_count == NULL || scheme_debug_symbols_count == 0) {
        return NULL;
    }
    const char* best_name = NULL;
    uintptr_t best_dist = (uintptr_t)-1;
    uintptr_t target_ip = (uintptr_t)ret_addr;
    
    for (uint64_t i = 0; i < scheme_debug_symbols_count; i++) {
        uintptr_t addr = (uintptr_t)scheme_debug_symbol_table[i].proc_addr;
        if (addr <= target_ip) {
            uintptr_t dist = target_ip - addr;
            if (dist < best_dist) {
                best_dist = dist;
                best_name = scheme_debug_symbol_table[i].orig_name;
            }
        }
    }
    return best_name;
}

void scheme_backtrace(void) {
    void** rbp;
    __asm__ volatile("movq %%rbp, %0" : "=r"(rbp));
    
    fprintf(stderr, "\n===================================================\n");
    fprintf(stderr, "              SCHEME STACK BACKTRACE               \n");
    fprintf(stderr, "===================================================\n");
    
    int frame_num = 0;
    while (rbp != NULL && rbp > (void**)0x1000) {
        void* ret_addr = rbp[1];
        if (!ret_addr) break;
        
        const char* proc_name = get_procedure_debug_name(ret_addr);
        if (proc_name) {
            fprintf(stderr, " Frame %2d: %s (at %p)\n", frame_num++, proc_name, ret_addr);
        } else {
            fprintf(stderr, " Frame %2d: 0x%lx\n", frame_num++, (unsigned long)ret_addr);
        }
        
        void** next_rbp = (void**)rbp[0];
        if (next_rbp <= rbp) break;
        rbp = next_rbp;
    }
    fprintf(stderr, "===================================================\n\n");
}

/* --- STATISTICAL POSIX CPU PROFILER --- */

typedef struct ProfSampleNode {
    const char* proc_name;
    uint64_t count;
    struct ProfSampleNode* next;
} prof_sample_node_t;

#define PROF_HT_SIZE 1024
static prof_sample_node_t* prof_sample_buckets[PROF_HT_SIZE];
static uint64_t total_prof_samples = 0;
static int profiler_running = 0;

static void prof_record_sample(const char* proc_name) {
    if (!proc_name) proc_name = "unknown/c-runtime";
    uint64_t hash = 5381;
    for (const char* p = proc_name; *p; p++) {
        hash = ((hash << 5) + hash) + *p;
    }
    uint64_t idx = hash % PROF_HT_SIZE;
    prof_sample_node_t* curr = prof_sample_buckets[idx];
    while (curr) {
        if (strcmp(curr->proc_name, proc_name) == 0) {
            curr->count++;
            total_prof_samples++;
            return;
        }
        curr = curr->next;
    }
    prof_sample_node_t* node = calloc(1, sizeof(prof_sample_node_t));
    node->proc_name = proc_name;
    node->count = 1;
    node->next = prof_sample_buckets[idx];
    prof_sample_buckets[idx] = node;
    total_prof_samples++;
}

#include <signal.h>
#include <sys/time.h>

static void scheme_sigprof_handler(int sig, siginfo_t* info, void* ucontext) {
    if (!profiler_running) return;
    ucontext_t* uc = (ucontext_t*)ucontext;
#if defined(__x86_64__)
    void* ip = (void*)uc->uc_mcontext.gregs[REG_RIP];
#else
    void* ip = NULL;
#endif
    if (ip) {
        const char* name = get_procedure_debug_name(ip);
        prof_record_sample(name);
    }
}

intptr_t scheme_start_profiler(void) {
    if (profiler_running) return 79;
    memset(prof_sample_buckets, 0, sizeof(prof_sample_buckets));
    total_prof_samples = 0;
    profiler_running = 1;
    
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = scheme_sigprof_handler;
    sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGPROF, &sa, NULL);
    
    struct itimerval timer;
    timer.it_interval.tv_sec = 0;
    timer.it_interval.tv_usec = 10000; // 10ms (100 Hz)
    timer.it_value = timer.it_interval;
    setitimer(ITIMER_PROF, &timer, NULL);
    return 79;
}

intptr_t scheme_stop_profiler(void) {
    if (!profiler_running) return 79;
    profiler_running = 0;
    struct itimerval timer;
    memset(&timer, 0, sizeof(timer));
    setitimer(ITIMER_PROF, &timer, NULL);
    return 79;
}

int compare_prof_nodes(const void* a, const void* b) {
    const prof_sample_node_t* n1 = *(const prof_sample_node_t**)a;
    const prof_sample_node_t* n2 = *(const prof_sample_node_t**)b;
    if (n2->count > n1->count) return 1;
    if (n2->count < n1->count) return -1;
    return 0;
}

intptr_t scheme_dump_profile_report(void) {
    scheme_stop_profiler();
    fprintf(stderr, "\n==============================================================================\n");
    fprintf(stderr, "                           SCHEME16 CPU PROFILE                               \n");
    fprintf(stderr, "==============================================================================\n");
    fprintf(stderr, "Total Samples: %lu (~%.2f s CPU time)\n\n", total_prof_samples, (double)total_prof_samples * 0.01);
    
    if (total_prof_samples == 0) {
        fprintf(stderr, "No samples collected.\n");
        fprintf(stderr, "==============================================================================\n\n");
        return 79;
    }
    
    prof_sample_node_t* list[PROF_HT_SIZE * 2];
    int count = 0;
    for (int i = 0; i < PROF_HT_SIZE; i++) {
        prof_sample_node_t* curr = prof_sample_buckets[i];
        while (curr) {
            list[count++] = curr;
            curr = curr->next;
        }
    }
    qsort(list, count, sizeof(prof_sample_node_t*), compare_prof_nodes);
    
    fprintf(stderr, "%-45s %12s %10s\n", "Procedure Name", "Samples", "Self %");
    fprintf(stderr, "------------------------------------------------------------------------------\n");
    for (int i = 0; i < count; i++) {
        double pct = ((double)list[i]->count / (double)total_prof_samples) * 100.0;
        fprintf(stderr, "%-45s %12lu %9.1f%%\n", list[i]->proc_name, list[i]->count, pct);
    }
    fprintf(stderr, "==============================================================================\n\n");
    return 79;
}

stackmap_entry_t* get_stackmap_entry(void* ret_addr) {
    uintptr_t hash = (((uintptr_t)ret_addr) >> 3) & (SM_CACHE_SIZE - 1);
    if (sm_cache[hash] && sm_cache[hash]->label == ret_addr) {
        return sm_cache[hash];
    }
    
    init_stackmap_index_if_needed();
    
    if (sorted_stackmap_count > 0) {
        stackmap_entry_t dummy;
        dummy.label = ret_addr;
        stackmap_entry_t* dummy_ptr = &dummy;
        stackmap_entry_t** res = (stackmap_entry_t**)bsearch(&dummy_ptr, sorted_stackmap_ptrs, sorted_stackmap_count, sizeof(stackmap_entry_t*), compare_stackmap_ptrs);
        if (res) {
            sm_cache[hash] = *res;
            return *res;
        }
    }
    
    for (int j = 0; j < dynamic_so_count; j++) {
        uint64_t* maps = dynamic_so_stackmaps[j];
        uint64_t dynamic_count = maps[0];
        stackmap_entry_t* d_entries = (stackmap_entry_t*)&maps[1];
        for (uint64_t i = 0; i < dynamic_count; i++) {
            if (d_entries[i].label == ret_addr) {
                sm_cache[hash] = &d_entries[i];
                return &d_entries[i];
            }
        }
    }
    
    return NULL; // Not found
}

void scheme_trigger_stackmap_dump_explicit(void* rbp_val, void* rsp_val) {
    printf("--- Stackmap Dump Start ---\n");
    
    thread_t* t = current_thread_descriptor;
    void* stack_bottom = t ? t->stack_bottom : (void*)UINTPTR_MAX;
    
    void** callee_frame = (void**)rbp_val;
    if (callee_frame == NULL) {
        printf("--- Stackmap Dump End ---\n\n");
        return;
    }
    void** curr = (void**)callee_frame[0]; // Scheme frame
    
    while (curr != NULL) {
        if ((uintptr_t)curr & 7) {
            printf("Unbound or corrupt frame pointer (unaligned): %p\n", curr);
            break;
        }
        if ((void*)curr < rsp_val || (void*)curr > (void*)((uintptr_t)stack_bottom + 65536)) {
            printf("Frame pointer out of bounds or recursive cycle: %p\n", curr);
            break;
        }
        
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);
        
        if (sm != NULL) {
            printf("Frame Safe Point RetAddr: %p\n", ret_addr);
            printf("Active Local Slots Count: %ld, FrameSize: %ld, ArgSlots: %ld\n",
                   (long)sm->local_count, (long)sm->frame_size_in_words, (long)sm->arg_count);
            
            for (uint64_t j = 0; j < sm->frame_size_in_words; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                if ((void*)slot_ptr >= (void*)curr || (void*)slot_ptr < rsp_val) {
                    printf("  Local Slot index out of bounds: %p\n", slot_ptr);
                    break;
                }
                intptr_t val = *slot_ptr;
                if ((val & 7) == 1) {
                    printf("  Local Slot [-%ld] ROOT Pointer: ", j + 1);
                    print_value(val);
                    printf("\n");
                }
            }
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                if ((void*)slot_ptr >= (void*)curr || (void*)slot_ptr < rsp_val) {
                    printf("  Arg Slot index out of bounds: %p\n", slot_ptr);
                    break;
                }
                intptr_t val = *slot_ptr;
                if ((val & 7) == 1) {
                    printf("  Arg Slot [-%ld] ROOT Pointer: ", j + 1);
                    print_value(val);
                    printf("\n");
                }
            }
        }
        
        if (curr[0] == stack_bottom || curr[0] == NULL) {
            break;
        }
        callee_frame = curr;
        curr = (void**)curr[0];
    }
    printf("--- Stackmap Dump End ---\n\n");
}

__attribute__((noinline, optimize("O0")))
void scheme_trigger_stackmap_dump() {
    void* rbp_val;
    void* rsp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    asm("movq %%rsp, %0" : "=r"(rsp_val));
    scheme_trigger_stackmap_dump_explicit(rbp_val, rsp_val);
}


int is_valid_heap_address(uint8_t* ptr) {
    extern char __executable_start[];
    extern char _end[];
    int in_nursery = 0;
    
    // GC is active, thread_table is stable. No mutex lock is needed as other threads are suspended,
    // but we can query safely.
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t->initialized && t->nursery_start && ptr >= t->nursery_start && ptr < t->nursery_end) {
            in_nursery = 1;
            break;
        }
    }
    int in_old_gen_active = (ptr >= old_gen_active_start && ptr < old_gen_active_end);
    int in_old_gen_inactive = (ptr >= old_gen_inactive_start && ptr < old_gen_inactive_end);
    int in_static_segment = (ptr >= (uint8_t*)__executable_start && ptr < (uint8_t*)_end);
    
    return (in_nursery || in_old_gen_active || in_old_gen_inactive || in_static_segment);
}

int is_valid_heap_ptr(intptr_t val) {
    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 0;
    uint8_t* ptr = (uint8_t*)(val - HEAP_PTR_TAG);
    if (((uintptr_t)ptr & 7) != 0) return 0;
    return is_valid_heap_address(ptr);
}

int gc_verbose = -1;
int gc_validate = -1;
int gc_poison = -1;

int validate_heap_pointer(intptr_t val, const char* context_msg, void* slot_addr) {
    if (gc_validate == -1) {
        gc_validate = getenv("SCHEME16_GC_VALIDATE") ? 1 : 0;
    }
    if (!gc_validate) return 1;

    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 1; // Not a heap pointer, valid

    uint8_t* ptr = (uint8_t*)(val - HEAP_PTR_TAG);

    int valid = 1;

    // 1. Alignment Check
    if (((uintptr_t)ptr & 7) != 0) {
        fprintf(stderr, "GC ERROR: Misaligned heap pointer 0x%lx in slot %p (%s)\n", (unsigned long)val, slot_addr, context_msg);
        valid = 0;
    }

    // 2. Bounds Check
    if (valid) {
        if (!is_valid_heap_address(ptr)) {
            fprintf(stderr, "GC ERROR: Out-of-bounds heap pointer 0x%lx in slot %p (%s)\n", (unsigned long)val, slot_addr, context_msg);
            valid = 0;
        }
    }

    // 3. Header Integrity Check
    if (valid) {
        uint64_t* hdr_ptr = (uint64_t*)(ptr - 8);
        uint64_t header = *hdr_ptr;

        if (header & (1ULL << 63)) { // Forwarding pointer
            intptr_t f_val = (intptr_t)(header & ~(1ULL << 63));
            if ((f_val & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
                fprintf(stderr, "GC ERROR: Bad forwarding tag 0x%lx in header at %p for pointer 0x%lx (%s)\n", (unsigned long)f_val, hdr_ptr, (unsigned long)val, context_msg);
                valid = 0;
            } else {
                uint8_t* f_ptr = (uint8_t*)(f_val - HEAP_PTR_TAG);
                if (((uintptr_t)f_ptr & 7) != 0) {
                    fprintf(stderr, "GC ERROR: Misaligned forwarding pointer 0x%lx in header at %p (%s)\n", (unsigned long)f_val, hdr_ptr, context_msg);
                    valid = 0;
                } else if ((f_ptr < old_gen_space1 || f_ptr >= old_gen_space1 + old_gen_size) &&
                           (f_ptr < old_gen_space2 || f_ptr >= old_gen_space2 + old_gen_size)) {
                    // Note: old_gen max size limit checking
                    fprintf(stderr, "GC ERROR: Forwarding pointer 0x%lx points outside Old Gen spaces in slot %p (%s)\n", (unsigned long)f_val, slot_addr, context_msg);
                    valid = 0;
                }
            }
        } else { // Regular header
            uint64_t type = header & HEAP_TYPE_MASK;
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);

            if (type > 14) { // TYPE_DOWNWARD_CONTINUATION is 14
                fprintf(stderr, "GC ERROR: Invalid object type %ld in header 0x%lx at %p for pointer 0x%lx (%s)\n",
                        (long)type, (unsigned long)header, hdr_ptr, (unsigned long)val, context_msg);
                valid = 0;
            } else {
                uint64_t nursery_size = nursery_end - nursery_start;
                uint64_t max_size = nursery_size > old_gen_size ? nursery_size : old_gen_size;
                if (payload_size > max_size) {
                    fprintf(stderr, "GC ERROR: Absurd payload size %ld in header 0x%lx at %p for pointer 0x%lx (%s)\n",
                            (long)payload_size, (unsigned long)header, hdr_ptr, (unsigned long)val, context_msg);
                    valid = 0;
                }
            }
        }
    }

    if (!valid) {
        extern void scheme_trigger_stackmap_dump(void);
        scheme_trigger_stackmap_dump();
        abort();
    }

    return 1;
}

int gc_in_major_cycle = 0;
void scheme_collect_garbage_major();

int is_in_nursery(void* ptr) {
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t->nursery_start && (uint8_t*)ptr >= t->nursery_start && (uint8_t*)ptr < t->nursery_end) {
            return 1;
        }
    }
    return 0;
}

int should_forward(void* ptr) {
    if (is_in_nursery(ptr)) {
        return 1;
    }
    if (gc_in_major_cycle) {
        if ((uint8_t*)ptr >= old_gen_inactive_start && (uint8_t*)ptr < old_gen_inactive_end) {
            return 1;
        }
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
    if (type == TYPE_BYTEVECTOR) {
        return (payload_size + 7) & ~7;
    }
    if (type == TYPE_STRING) {
        return ((payload_size + 1) + 7) & ~7;
    }
    return payload_size;
}

intptr_t forward(intptr_t val) {
    if (!is_heap_ptr(val)) return val;
    validate_heap_pointer(val, "forwarding val", NULL);
    
    void* old_ptr = (void*)(val - HEAP_PTR_TAG);
    if (!should_forward(old_ptr)) return val;
    
    uint64_t* old_hdr_ptr = (uint64_t*)((uint8_t*)old_ptr - 8);
    uint64_t header = *old_hdr_ptr;
    if (header & (1ULL << 63)) {
        return (intptr_t)(header & ~(1ULL << 63));
    }
    
    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    uint64_t type = header & HEAP_TYPE_MASK;
    uint64_t alloc_size = get_object_alloc_size(type, payload_size);
    
    uint64_t total_object_size = alloc_size + 8;
    if (old_gen_active_free + total_object_size > old_gen_active_end) {
        fprintf(stderr, "Fatal Error: Out of memory (Old Gen space exhausted). Free=%p, End=%p, SizeNeeded=%ld\n",
                old_gen_active_free, old_gen_active_end, (long)total_object_size);
        exit(1);
    }
    
    // Track promoted bytes per thread nursery
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start &&
            (uint8_t*)old_ptr >= t->nursery_start && (uint8_t*)old_ptr < t->nursery_end) {
            t->bytes_promoted_this_cycle += total_object_size;
            break;
        }
    }
    
    // Copy header + payload (up to alloc_size) to Old Gen
    uint8_t* target_addr = old_gen_active_free;
    for (uint64_t i = 0; i < total_object_size; i++) {
        target_addr[i] = ((uint8_t*)old_hdr_ptr)[i];
    }
    old_gen_active_free += total_object_size;
    if (gc_debug == 1) {
        fprintf(stderr, "[GC] Promoted object from %p to %p, New Free=%p\n", old_ptr, target_addr, old_gen_active_free);
    }
    
    // New payload pointer
    intptr_t new_val = ((intptr_t)(target_addr + 8)) | HEAP_PTR_TAG;
    
    // Leave forwarding pointer in header word with bit 63 set
    *old_hdr_ptr = ((uint64_t)new_val) | (1ULL << 63);
    
    return new_val;
}

intptr_t allocate_pair(intptr_t car, intptr_t cdr);

void scheme_push_exception_handler(intptr_t handler) {
    thread_t* self = current_thread_descriptor;
    self->exception_handler = allocate_pair(handler, self->exception_handler);
}

void scheme_pop_exception_handler() {
    thread_t* self = current_thread_descriptor;
    if (self->exception_handler != 47) { // not #f
        intptr_t* payload = (intptr_t*)(self->exception_handler - 1);
        self->exception_handler = payload[1]; // cdr
    }
}

intptr_t scheme_get_current_handler() {
    thread_t* self = current_thread_descriptor;
    if (self->exception_handler == 47) return 47; // #f
    intptr_t* payload = (intptr_t*)(self->exception_handler - 1);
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

void scheme_collect_garbage();

intptr_t scheme_capture_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid) {
    uint8_t* free_ptr = r15;
    thread_t* self = current_thread_descriptor;
    
    // Calculate stack size to copy
    intptr_t stack_bytes = (uint8_t*)scheme_stack_bottom - (uint8_t*)scheme_rsp;
    if (stack_bytes < 0) {
        fprintf(stderr, "Fatal Error: Stack underflow/corruption in continuation capture!\n");
        exit(1);
    }
    stack_bytes = (stack_bytes + 7) & ~7; // Align to 8-byte boundary to prevent buffer overflow
    
    int stack_words = stack_bytes / 8;
    int payload_words = 9 + stack_words; // 5 metadata + 3 saved registers + 1 exception_handler + stack_words
    int total_bytes = (payload_words + 1) * 8; // +1 for header word
    
    if (free_ptr + total_bytes > r14) {
        // Trigger GC to free up nursery space!
        scheme_collect_garbage();
        free_ptr = r15; // Re-load register r15
        if (free_ptr + total_bytes > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in continuation capture even after GC! free_ptr=%p, total_bytes=%ld, r14=%p (nursery limit), nursery_start=%p, nursery_size_env=%s\n",
                    free_ptr, (long)total_bytes, r14, nursery_start, getenv("SCHEME16_NURSERY_SIZE"));
            exit(1);
        }
    }
    
    // Header: (payload_words * 8 + stack_bytes) << HEAP_TYPE_SHIFT | TYPE_CONTINUATION | (asid << 36)
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)(payload_words * 8 + stack_bytes) << HEAP_TYPE_SHIFT) | TYPE_CONTINUATION | (asid << 36));
    
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    payload[0] = (intptr_t)scheme_rbp;
    payload[1] = (intptr_t)scheme_rsp;
    payload[2] = (intptr_t)stack_bytes;
    payload[3] = ret_addr;
    payload[4] = (intptr_t)scheme_stack_bottom;
    
    // Save active Scheme registers at capture time
    payload[5] = self->saved_rbx;
    payload[6] = self->saved_r12;
    payload[7] = self->saved_r13;
    
    // Save exception handler stack
    payload[8] = self->exception_handler;
    
    // Copy stack memory to payload[9]
    memcpy(&payload[9], scheme_rsp, stack_bytes);
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

intptr_t scheme_capture_downward_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid) {
    uint8_t* free_ptr = r15;
    thread_t* self = current_thread_descriptor;
    int payload_words = 5;
    int total_bytes = (payload_words + 1) * 8; // 48 bytes
    
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_bytes > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in downward continuation capture!\n");
            exit(1);
        }
    }
    
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)payload_words * 8 << HEAP_TYPE_SHIFT) | TYPE_DOWNWARD_CONTINUATION | (asid << 36));
    
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    payload[0] = (intptr_t)scheme_rbp;
    payload[1] = (intptr_t)scheme_rsp;
    payload[2] = ret_addr;
    payload[3] = (intptr_t)scheme_stack_bottom;
    payload[4] = self->exception_handler;
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

void scheme_restore_continuation(intptr_t cont_obj, intptr_t val) {
    uint64_t header = *(uint64_t*)(cont_obj - HEAP_PTR_TAG - 8);
    uint64_t type = header & HEAP_TYPE_MASK;
    intptr_t* payload = (intptr_t*)(cont_obj - HEAP_PTR_TAG);
    intptr_t* scheme_rbp = (intptr_t*)payload[0];
    intptr_t* scheme_rsp = (intptr_t*)payload[1];
    thread_t* self = current_thread_descriptor;

    if (type == TYPE_DOWNWARD_CONTINUATION) {
        intptr_t ret_addr = payload[2];
        void* current_rbp;
        asm volatile("movq %%rbp, %0" : "=r"(current_rbp));
        
        if (scheme_rsp == NULL || (uintptr_t)current_rbp > (uintptr_t)scheme_rbp) {
            fprintf(stderr, "Fatal Error: Downward continuation escaped dynamic extent!\n");
            exit(1);
        }
        
        // Restore exception handler
        self->exception_handler = payload[4];

        register intptr_t* r_rsp asm("r8") = scheme_rsp;
        register intptr_t* r_rbp asm("r9") = scheme_rbp;
        register intptr_t r_val asm("rax") = val;
        register intptr_t r_ret asm("rdx") = ret_addr;
        asm volatile (
            "movq %0, %%rsp\n\t" // Restore actual stack pointer
            "movq %1, %%rbp\n\t" // Restore actual frame pointer
            "jmp *%3\n\t"        // Jump to captured return address!
            :
            : "r"(r_rsp), "r"(r_rbp), "r"(r_val), "r"(r_ret)
            : "memory"
        );
    } else {
        intptr_t stack_bytes = payload[2];
        intptr_t ret_addr = payload[3];
        
        // Restore captured Scheme registers back to thread descriptor
        self->saved_rbx = payload[5];
        self->saved_r12 = payload[6];
        self->saved_r13 = payload[7];
        
        // Restore exception handler
        self->exception_handler = payload[8];
        
        void* stack_src = &payload[9];
        intptr_t stack_words = stack_bytes >> 3;
        register void* r_src asm("rsi") = stack_src;
        register void* r_dst asm("rdi") = scheme_rsp;
        register intptr_t r_words asm("rcx") = stack_words;
        register intptr_t* r_rsp asm("r8") = scheme_rsp;
        register intptr_t* r_rbp asm("r9") = scheme_rbp;
        register intptr_t r_val asm("rax") = val;
        register intptr_t r_ret asm("rdx") = ret_addr;
        asm volatile (
            "movq %3, %%rsp\n\t" // Temporarily switch %rsp to scheme_rsp
            "cld\n\t"
            "rep movsq\n\t"     // Copy saved stack in quadwords
            "movq %3, %%rsp\n\t" // Restore actual stack pointer
            "movq %4, %%rbp\n\t" // Restore actual frame pointer
            "jmp *%6\n\t"        // Jump to captured return address!
            :
            : "r"(r_src), "r"(r_dst), "r"(r_words), "r"(r_rsp), "r"(r_rbp), "r"(r_val), "r"(r_ret)
            : "memory"
        );
    }
}

intptr_t safe_call_scheme_entry(intptr_t (*entry)(void*, void*), void* nursery_start, void* nursery_end) {
    intptr_t res;
    asm volatile (
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%rbx, 208(%%r11)\n\t"
        "movq %%r12, 216(%%r11)\n\t"
        "movq %%r13, 224(%%r11)\n\t"
        "call *%3\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%r15, 176(%%r11)\n\t"
        "movq 208(%%r11), %%rbx\n\t"
        "movq 216(%%r11), %%r12\n\t"
        "movq 224(%%r11), %%r13\n\t"
        : "=a"(res), "+D"(nursery_start), "+S"(nursery_end)
        : "r"(entry)
        : "rcx", "rdx", "r8", "r9", "r10", "r11"
    );
    return res;
}

intptr_t call_scheme_procedure(intptr_t proc_val) {
    intptr_t* closure = (intptr_t*)(proc_val - 1);
    void* entry_label = (void*)closure[0];
    
    register intptr_t r10_val asm("r10") = proc_val;
    register void* rdx_val asm("rdx") = entry_label;
    register intptr_t rax_val asm("rax") = 0;
    
    intptr_t res;
    asm volatile (
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%rbx, 208(%%r11)\n\t"
        "movq %%r12, 216(%%r11)\n\t"
        "movq %%r13, 224(%%r11)\n\t"
        "call *%2\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%r15, 176(%%r11)\n\t"
        "movq 208(%%r11), %%rbx\n\t"
        "movq 216(%%r11), %%r12\n\t"
        "movq 224(%%r11), %%r13\n\t"
        : "=a"(res), "+r"(r10_val), "+r"(rdx_val)
        : "r"(rax_val)
        : "rcx", "rsi", "rdi", "r8", "r9", "r11"
    );
    return res;
}

void* scheme_thread_entry(void* arg) {
    thread_t* self = (thread_t*)arg;
    current_thread_descriptor = self;
    
    uint64_t nursery_size = 16 * 1024 * 1024; // 16MB default
    char* env_size = getenv("SCHEME16_NURSERY_SIZE");
    if (env_size) {
        nursery_size = strtoull(env_size, NULL, 10);
    }
    
    nursery_start = malloc(nursery_size);
    nursery_end = nursery_start + nursery_size;
    uint64_t safety_margin = nursery_size / 8;
    if (safety_margin > 8 * 1024 * 1024) {
        safety_margin = 8 * 1024 * 1024;
    }
    nursery_end_effective = nursery_end - safety_margin;
    
    remembered_set = malloc(remembered_set_capacity * sizeof(intptr_t*));
    remembered_set_count = 0;
    
    self->nursery_start = nursery_start;
    self->nursery_end = nursery_end;
    self->nursery_free = nursery_start;
    self->remembered_set_ptr = &remembered_set;
    self->remembered_set_count_ptr = &remembered_set_count;
    self->active_syscall_buffer_ptr = &active_syscall_buffer;
    self->remembered_set_base = remembered_set;
    self->last_seen_gc_cycle = gc_cycle_count;
    
    r15 = nursery_start;
    r14 = nursery_end_effective;
    
    void* rbp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    scheme_stack_bottom = rbp_val;
    self->stack_bottom = rbp_val;
    
    pthread_mutex_lock(&thread_table_mutex);
    self->state = THREAD_BLOCKED;
    self->initialized = 1;
    pthread_mutex_unlock(&thread_table_mutex);

    pthread_mutex_lock(&resume_mutex);
    while (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
        pthread_cond_wait(&resume_cond, &resume_mutex);
    }
    pthread_mutex_unlock(&resume_mutex);

    __atomic_store_n(&self->state, THREAD_RUNNING, __ATOMIC_SEQ_CST);
    
    self->result = call_scheme_procedure(self->thunk);
    
    // Atomically transition to THREAD_TERMINATED to prevent GC race deadlocks
    while (1) {
        thread_state_t expected = THREAD_RUNNING;
        if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_TERMINATED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
            break;
        }
        if (expected == THREAD_SUSPEND_PENDING) {
            if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_TERMINATED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
                // Thread was marked suspend pending by GC coordinator; we MUST post the ACK before terminating
                sem_post(&suspend_ack_sem);
                break;
            }
        } else if (expected == THREAD_SUSPENDED) {
            if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_TERMINATED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
                sem_post(&suspend_ack_sem);
                break;
            }
        } else {
            // If already terminated or blocked, just break
            break;
        }
    }
    
    self->stack_bottom = NULL;
    self->remembered_set_ptr = NULL;
    self->remembered_set_count_ptr = NULL;
    self->active_syscall_buffer_ptr = NULL;
    return NULL;
}

intptr_t scheme_thread_make(intptr_t thunk, uint64_t asid) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 24 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in thread allocation!\n");
            exit(1);
        }
    }
    
    thread_t* t = calloc(1, sizeof(thread_t));
    t->sys_thread = 0;
    t->state = THREAD_SUSPENDED;
    t->thunk = thunk;
    t->result = 47;
    t->stack_bottom = NULL;
    t->saved_rbp = NULL;
    t->saved_rsp = NULL;
    t->initialized = 0;
    t->saved_rbx = 0;
    t->saved_r12 = 0;
    t->saved_r13 = 0;
    t->blocking_c_call_return_address = NULL;
    t->exception_handler = 47; // #f
    t->active_wind_handlers = 19; // '()
    t->last_seen_gc_cycle = gc_cycle_count;
    
    register_thread(t);
    
    *(uint64_t*)free_ptr = (16ULL << HEAP_TYPE_SHIFT) | TYPE_THREAD | (asid << 36);
    *(thread_t**)(free_ptr + 8) = t;
    *(intptr_t*)(free_ptr + 16) = thunk;
    
    r15 = free_ptr + 24;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_thread_start(intptr_t thread_obj) {
    thread_t* t = *(thread_t**)(thread_obj - 1);
    if (pthread_create(&t->sys_thread, NULL, scheme_thread_entry, t) != 0) {
        fprintf(stderr, "Fatal Error: Failed to create pthread!\n");
        exit(1);
    }
    return thread_obj;
}

intptr_t scheme_thread_yield() {
    sched_yield();
    return 79;
}

intptr_t scheme_thread_join(intptr_t thread_obj) {
    thread_t* t = *(thread_t**)(thread_obj - 1);
    scheme_enter_blocking_call();
    pthread_join(t->sys_thread, NULL);
    scheme_exit_blocking_call();
    intptr_t res = t->result;
    
    if (t->nursery_start) {
        free(t->nursery_start);
    }
    if (t->remembered_set_base) {
        free(t->remembered_set_base);
    }
    
    deregister_thread(t);
    free(t);
    return res;
}

intptr_t scheme_mutex_make(uint64_t asid) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 16 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 16 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in mutex allocation!\n");
            exit(1);
        }
    }
    
    pthread_mutex_t* m = malloc(sizeof(pthread_mutex_t));
    pthread_mutex_init(m, NULL);
    
    *(uint64_t*)free_ptr = (8ULL << HEAP_TYPE_SHIFT) | TYPE_MUTEX | (asid << 36);
    *(pthread_mutex_t**)(free_ptr + 8) = m;
    
    r15 = free_ptr + 16;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_mutex_lock(intptr_t mutex_obj) {
    pthread_mutex_t* m = *(pthread_mutex_t**)(mutex_obj - 1);
    scheme_enter_blocking_call();
    pthread_mutex_lock(m);
    scheme_exit_blocking_call();
    return 111;
}

intptr_t scheme_mutex_unlock(intptr_t mutex_obj) {
    pthread_mutex_t* m = *(pthread_mutex_t**)(mutex_obj - 1);
    pthread_mutex_unlock(m);
    return 111;
}

intptr_t scheme_sys_condvar_make(uint64_t asid) {
    pthread_cond_t* cv = malloc(sizeof(pthread_cond_t));
    pthread_cond_init(cv, NULL);
    
    uint8_t* free_ptr = r15;
    if (free_ptr + 16 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
    }
    *(uint64_t*)free_ptr = (8ULL << HEAP_TYPE_SHIFT) | TYPE_CONDVAR | (asid << 36);
    *(pthread_cond_t**)(free_ptr + 8) = cv;
    
    r15 = free_ptr + 16;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_sys_condvar_wait(intptr_t cond_obj, intptr_t mutex_obj) {
    pthread_cond_t* cv = *(pthread_cond_t**)(cond_obj - 1);
    pthread_mutex_t* m = *(pthread_mutex_t**)(mutex_obj - 1);
    scheme_enter_blocking_call();
    pthread_cond_wait(cv, m);
    scheme_exit_blocking_call();
    return 111;
}

intptr_t scheme_sys_condvar_signal(intptr_t cond_obj) {
    pthread_cond_t* cv = *(pthread_cond_t**)(cond_obj - 1);
    pthread_cond_signal(cv);
    return 111;
}

intptr_t scheme_sys_condvar_broadcast(intptr_t cond_obj) {
    pthread_cond_t* cv = *(pthread_cond_t**)(cond_obj - 1);
    pthread_cond_broadcast(cv);
    return 111;
}



static int __attribute__((unused)) is_slot_in_any_scheme_frame(void** curr_slot, thread_t* t, void* rbp_val) {
    void* fake_frame[2];
    void** callee_frame;
    if (t->state == THREAD_BLOCKED && t->blocking_c_call_return_address) {
        fake_frame[0] = t->last_scheme_rbp;
        fake_frame[1] = t->blocking_c_call_return_address;
        callee_frame = fake_frame;
    } else {
        callee_frame = (void**)rbp_val;
    }
    if (callee_frame == NULL) return 0;
    void** curr = (void**)callee_frame[0];
    
    while (curr != NULL) {
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);
        if (sm != NULL) {
            void** frame_start = (void**)curr - 1;
            void** frame_end = (void**)curr - sm->frame_size_in_words - 1;
            if (curr_slot <= frame_start && curr_slot > frame_end) {
                int slot_idx = (void**)curr - curr_slot;
                fprintf(stderr, "[GC STACKMAP WARNING] Missing root slot %p (offset -%d(%%rbp) in frame %p RBP=%p, local_count=%ld, frame_size=%ld, arg_count=%ld) containing val=0x%lx\n",
                        curr_slot, slot_idx * 8, sm->label, curr, (long)sm->local_count, (long)sm->frame_size_in_words, (long)sm->arg_count, (long)*curr_slot);
                fflush(stderr);
                return 1;
            }
        }
        if (curr[0] == t->stack_bottom) break;
        callee_frame = curr;
        curr = (void**)curr[0];
    }
    return 0;
}

void trace_stack_for_thread(thread_t* t, void* rbp_val) {
    void* fake_frame[2];
    void** callee_frame;
    if (t->state == THREAD_BLOCKED && t->blocking_c_call_return_address) {
        fake_frame[0] = t->last_scheme_rbp;
        fake_frame[1] = t->blocking_c_call_return_address;
        callee_frame = fake_frame;
    } else {
        callee_frame = (void**)rbp_val;
    }
    if (callee_frame == NULL) return;
    void** curr = (void**)callee_frame[0]; // Scheme frame
    
    while (curr != NULL) {
        void* saved_rbp = NULL;
        if (((uintptr_t)curr & 7) == 0 && (uintptr_t)curr > 0x1000) {
            saved_rbp = curr[0];
        }
        if (gc_verbose == 1) {
            fprintf(stderr, "[GC Stack Walk Debug] curr=%p, saved_rbp=%p, ret_addr=%p\n", curr, saved_rbp, callee_frame[1]);
            fflush(stderr);
        }
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);
        
        if (sm != NULL) {
            if (gc_verbose == 1) {
                fprintf(stderr, "[GC Trace Thread %p] Frame RBP: %p, RetAddr: %p, LocalSlots: %ld, FrameSize: %ld, ArgSlots: %ld\n",
                       (void*)t->sys_thread, curr, ret_addr, (long)sm->local_count, (long)sm->frame_size_in_words, (long)sm->arg_count);
                fflush(stderr);
            }
            // 1. Scan active local slots
            for (uint64_t j = 0; j < sm->local_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack local slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
            // 2. Scan pushed argument slots
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack arg slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
        }
        
        if (curr[0] == t->stack_bottom) {
            break;
        }
        callee_frame = curr;
        curr = (void**)curr[0];
    }
}

static void format_bytes(char* buf, size_t buf_size, uint64_t bytes) {
    if (bytes >= 1024 * 1024) {
        if (bytes % (1024 * 1024) == 0) {
            snprintf(buf, buf_size, "%luMB", bytes / (1024 * 1024));
        } else {
            snprintf(buf, buf_size, "%.2fMB", (double)bytes / (1024 * 1024));
        }
    } else if (bytes >= 1024) {
        if (bytes % 1024 == 0) {
            snprintf(buf, buf_size, "%luKB", bytes / 1024);
        } else {
            snprintf(buf, buf_size, "%.2fKB", (double)bytes / 1024);
        }
    } else {
        snprintf(buf, buf_size, "%luB", bytes);
    }
}

static void refresh_nursery_registers(thread_t* self) {
    nursery_start = self->nursery_start;
    nursery_end = self->nursery_end;
    uint64_t safety_margin = (nursery_end - nursery_start) / 8;
    if (safety_margin > 8 * 1024 * 1024) {
        safety_margin = 8 * 1024 * 1024;
    }
    nursery_end_effective = nursery_end - safety_margin;
    asm volatile("movq %0, %%r15" : : "r"(nursery_start) : "memory");
    asm volatile("movq %0, %%r14" : : "r"(nursery_end_effective) : "memory");
}

void scheme_collect_garbage_internal() {
    uint8_t* initial_old_gen_active_free = old_gen_active_free;
    gc_cycle_count++;
    for (int i = 0; i < active_thread_count; i++) {
        if (active_threads[i]) {
            active_threads[i]->bytes_promoted_this_cycle = 0;
        }
    }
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

    // Suspend other threads
    suspend_all_threads();

    if (gc_verbose == 1) {
        fprintf(stderr, "[GC Thread Table] active_thread_count=%d\n", active_thread_count);
        for (int i = 0; i < active_thread_count; i++) {
            thread_t* t = active_threads[i];
            fprintf(stderr, "  Thread %p: sys_thread=%lx, state=%d, initialized=%d, saved_rbp=%p, last_scheme_rbp=%p\n",
                    t, (unsigned long)t->sys_thread, t->state, t->initialized, t->saved_rbp, t->last_scheme_rbp);
        }
    }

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
        if (is_valid_heap_ptr(t->saved_rbx)) {
            validate_heap_pointer(t->saved_rbx, "saved_rbx root during GC", &t->saved_rbx);
            t->saved_rbx = forward(t->saved_rbx);
        }
        if (is_valid_heap_ptr(t->saved_r12)) {
            validate_heap_pointer(t->saved_r12, "saved_r12 root during GC", &t->saved_r12);
            t->saved_r12 = forward(t->saved_r12);
        }
        if (is_valid_heap_ptr(t->saved_r13)) {
            validate_heap_pointer(t->saved_r13, "saved_r13 root during GC", &t->saved_r13);
            t->saved_r13 = forward(t->saved_r13);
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

    // Scan global roots
    intptr_t global_roots_count = (intptr_t)scheme_global_roots[0];
    for (intptr_t i = 1; i <= global_roots_count; i++) {
        intptr_t* root_ptr = scheme_global_roots[i];
        intptr_t val = *root_ptr;
        if (is_heap_ptr(val)) {
            validate_heap_pointer(val, "global variable root during GC", root_ptr);
            *root_ptr = forward(val);
        }
    }

    // 1.5 Walk Remembered Set (Minor GC only) of all active threads
    if (!gc_in_major_cycle) {
        for (int t_idx = 0; t_idx < active_thread_count; t_idx++) {
            thread_t* t = active_threads[t_idx];
            if (t->remembered_set_ptr && t->remembered_set_count_ptr) {
                intptr_t** rem_set = *(t->remembered_set_ptr);
                intptr_t rem_count = *(t->remembered_set_count_ptr);
                for (intptr_t i = 0; i < rem_count; i++) {
                    intptr_t* slot_ptr = rem_set[i];
                    intptr_t val = *slot_ptr;
                    if (is_heap_ptr(val) && is_in_nursery((void*)(val - HEAP_PTR_TAG))) {
                        validate_heap_pointer(val, "remembered set slot during GC", slot_ptr);
                        *slot_ptr = forward(val);
                    }
                }
                *(t->remembered_set_count_ptr) = 0;
            }
        }
    }
    
    // 2. Scan Old Gen to forward reachable child elements
    uint8_t* scan = gc_in_major_cycle ? old_gen_active_start : initial_old_gen_active_free;
    while (scan < old_gen_active_free) {
        uint64_t header = *(uint64_t*)scan;
        uint64_t payload_size = GET_PAYLOAD_SIZE(header);
        uint64_t type = header & HEAP_TYPE_MASK;
        
        intptr_t* payload = (intptr_t*)(scan + 8);
        
        if (type == TYPE_PAIR || type == TYPE_RATIONAL || type == TYPE_COMPLEX) {
            // Pair, Rational, Complex: 2-word payloads containing Scheme pointers/values
            if (is_heap_ptr(payload[0])) {
                validate_heap_pointer(payload[0], "pair/rational/complex slot 0 during heap scan", &payload[0]);
                payload[0] = forward(payload[0]);
            }
            if (is_heap_ptr(payload[1])) {
                validate_heap_pointer(payload[1], "pair/rational/complex slot 1 during heap scan", &payload[1]);
                payload[1] = forward(payload[1]);
            }
        } else if (type == TYPE_CLOSURE) {
            // Closure: skip slot 0, forward captured vars
            uint64_t captured_count = (payload_size / 8) - 1;
            if (gc_verbose == 1) {
                fprintf(stderr, "[GC Scan] Scanning closure %p (header %p), captured_count=%ld\n", payload, (void*)((uint8_t*)payload - 8), (long)captured_count);
                fflush(stderr);
            }
            for (uint64_t i = 0; i < captured_count; i++) {
                intptr_t old_val = payload[1 + i];
                if (is_heap_ptr(old_val)) {
                    validate_heap_pointer(old_val, "closure captured variable during heap scan", &payload[1 + i]);
                    payload[1 + i] = forward(old_val);
                    if (gc_verbose == 1) {
                        fprintf(stderr, "  Captured Var %ld (%p): %ld (0x%lx) -> %ld (0x%lx)\n",
                                (long)i, &payload[1 + i], (long)old_val, (unsigned long)old_val, (long)payload[1 + i], (unsigned long)payload[1 + i]);
                        fflush(stderr);
                    }
                } else {
                    if (gc_verbose == 1) {
                        fprintf(stderr, "  Captured Var %ld (%p): %ld (0x%lx) (not heap)\n",
                                (long)i, &payload[1 + i], (long)old_val, (unsigned long)old_val);
                        fflush(stderr);
                    }
                }
            }
        } else if (type == TYPE_CONTINUATION) {
            // Scan saved registers and exception handler in payload[5..8]
            for (int j = 5; j < 9; j++) {
                if (is_heap_ptr(payload[j])) {
                    validate_heap_pointer(payload[j], "continuation saved register/handler during GC", &payload[j]);
                    payload[j] = forward(payload[j]);
                }
            }
            // Continuation stack-walk
            intptr_t* scheme_rbp = (intptr_t*)payload[0];
            intptr_t* scheme_rsp = (intptr_t*)payload[1];
            
            uint8_t* stack_buf = (uint8_t*)&payload[9];
            intptr_t stack_offset = stack_buf - (uint8_t*)scheme_rsp;
            void* cont_stack_bottom = (void*)payload[4];
            
            void** w_curr = (void**)scheme_rbp;
            void* curr_ret_addr = (void*)payload[3];
            void** callee_copied __attribute__((unused)) = NULL;
            
            while (w_curr != NULL) {
                void** curr_copied = (void**)((uint8_t*)w_curr + stack_offset);
                if (w_curr == (void**)cont_stack_bottom) {
                    break;
                }
                void* next_ret_addr = curr_copied[1];
                
                stackmap_entry_t* sm = get_stackmap_entry(curr_ret_addr);
                if (sm != NULL) {
                    // 1. Scan active local slots
                    for (uint64_t j = 0; j < sm->frame_size_in_words; j++) {
                        intptr_t* slot_ptr = (intptr_t*)curr_copied - 1 - j;
                        intptr_t val = *slot_ptr;
                        if (is_heap_ptr(val)) {
                            validate_heap_pointer(val, "continuation stack local during heap scan", slot_ptr);
                            *slot_ptr = forward(val);
                        }
                    }
                    // 2. Scan pushed argument slots
                    for (uint64_t j = 0; j < sm->arg_count; j++) {
                        intptr_t* slot_ptr = (intptr_t*)curr_copied - sm->frame_size_in_words - 1 - j;
                        intptr_t val = *slot_ptr;
                        if (is_heap_ptr(val)) {
                            validate_heap_pointer(val, "continuation stack arg during heap scan", slot_ptr);
                            *slot_ptr = forward(val);
                        }
                    }
                }
                
                callee_copied = curr_copied;
                curr_ret_addr = next_ret_addr;
                w_curr = (void**)curr_copied[0];
            }
        } else if (type == TYPE_VECTOR) {
            // Vector: scan and forward every slot
            uint64_t element_count = payload_size / 8;
            for (uint64_t i = 0; i < element_count; i++) {
                if (is_heap_ptr(payload[i])) {
                    validate_heap_pointer(payload[i], "vector element during heap scan", &payload[i]);
                    payload[i] = forward(payload[i]);
                }
            }
        } else if (type == TYPE_PORT) {
            // Port: forward filename (payload[1]), skip raw FILE* (payload[0])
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

        
        uint64_t skip_size = get_object_alloc_size(type, payload_size);
        scan += (skip_size + 8);
    }
    
    remembered_set_count = 0;

    // Reset nursery_free for all threads since their nurseries are collected
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start) {
            if (gc_poison == 1) {
                memset(t->nursery_start, 0x55, t->nursery_end - t->nursery_start);
            }
            t->nursery_free = t->nursery_start;
        }
    }

    // Process per-thread nursery promotion rates (Minor GC only)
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
                
                if (percent_moved > 30.0) {
                    t->consecutive_high_promotions++;
                    if (t->consecutive_high_promotions >= 2) {
                        uint64_t new_nursery_size = nursery_sz * 2;
                        uint8_t* new_ptr = malloc(new_nursery_size);
                        if (new_ptr) {
                            free(t->nursery_start);
                            t->nursery_start = new_ptr;
                            t->nursery_end = new_ptr + new_nursery_size;
                            t->nursery_free = new_ptr;
                            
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

    // Process Old Gen fullness tracking
    uint64_t old_gen_used = old_gen_active_free - old_gen_active_start;
    uint64_t old_gen_total = old_gen_active_end - old_gen_active_start;
    double percent_full = old_gen_total > 0 ? ((double)old_gen_used / old_gen_total) * 100.0 : 0.0;

    if (gc_verbose == 1) {
        if (gc_in_major_cycle) {
            fprintf(stderr, "[GC] %.0f%% of oldgen size full after move\n", percent_full);
            
            if (percent_full > 50.0) {
                consecutive_high_old_gen_majors++;
                if (consecutive_high_old_gen_majors >= 2) {
                    old_gen_resize_pending = 1;
                    fprintf(stderr, "[GC] Old Gen fullness exceeded 50%% after two consecutive Major GCs. Resize pending...\n");
                    consecutive_high_old_gen_majors = 0;
                }
            } else {
                consecutive_high_old_gen_majors = 0;
            }
        } else {
            // For minor GC, still print the general promotion rate across all threads combined for logging
            uint64_t bytes_moved = old_gen_active_free - initial_old_gen_active_free;
            uint64_t total_nursery_size = 0;
            for (int i = 0; i < active_thread_count; i++) {
                thread_t* t = active_threads[i];
                if (t && t->initialized && t->nursery_start) {
                    total_nursery_size += (t->nursery_end - t->nursery_start);
                }
            }
            double combined_percent = total_nursery_size > 0 ? ((double)bytes_moved / total_nursery_size) * 100.0 : 0.0;
            char nursery_str[32];
            format_bytes(nursery_str, sizeof(nursery_str), total_nursery_size);
            fprintf(stderr, "[GC] %.0f%% of %s moved to old gen\n", combined_percent, nursery_str);
        }
    }

    refresh_nursery_registers(current_thread_descriptor);
    current_thread_descriptor->last_seen_gc_cycle = gc_cycle_count;

    // Resume other threads
    resume_all_threads();
}

void scheme_collect_garbage() {
    thread_t* self = current_thread_descriptor;
    if (self) {
        pthread_mutex_lock(&resume_mutex);
        if (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
            self->state = THREAD_SUSPENDED;
            
            void* rbp_val;
            void* rsp_val;
            asm("movq %%rbp, %0" : "=r"(rbp_val));
            asm("movq %%rsp, %0" : "=r"(rsp_val));
            self->saved_rbp = rbp_val;
            self->saved_rsp = rsp_val;
            
            sem_post(&suspend_ack_sem);
            
            while (self->state == THREAD_SUSPENDED) {
                pthread_cond_wait(&resume_cond, &resume_mutex);
            }
            pthread_mutex_unlock(&resume_mutex);
            
            refresh_nursery_registers(self);
            self->last_seen_gc_cycle = gc_cycle_count;
            return;
        }
        pthread_mutex_unlock(&resume_mutex);
    }

    uint64_t total_nursery_size = 0;
    pthread_mutex_lock(&thread_table_mutex);
    for (int i = 0; i < active_thread_count; i++) {
        total_nursery_size += (active_threads[i]->nursery_end - active_threads[i]->nursery_start);
    }
    pthread_mutex_unlock(&thread_table_mutex);

    if ((uint64_t)(old_gen_active_end - old_gen_active_free) < total_nursery_size || old_gen_resize_pending) {
        if (old_gen_resize_pending) {
            fprintf(stderr, "[GC] Escalating minor GC to Major GC to process old gen resize...\n");
        } else {
            fprintf(stderr, "[GC] Low Old Gen space. Running Major GC first...\n");
        }
        scheme_collect_garbage_major();
        if ((uint64_t)(old_gen_active_end - old_gen_active_free) < total_nursery_size) {
            fprintf(stderr, "[GC] Old Gen remaining space (%lu B) still smaller than nursery size (%lu B) after Major GC. Forcing immediate Old Gen resize...\n",
                    (unsigned long)(old_gen_active_end - old_gen_active_free), (unsigned long)total_nursery_size);
            old_gen_resize_pending = 1;
            scheme_collect_garbage_major();
            if ((uint64_t)(old_gen_active_end - old_gen_active_free) < total_nursery_size) {
                fprintf(stderr, "Fatal Error: Out of memory (Old Gen space too small even after forced Major GC resizing to %lu B).\n", (unsigned long)old_gen_size);
                exit(1);
            }
        }
    }
    scheme_collect_garbage_internal();
}

void scheme_collect_garbage_major() {
    gc_in_major_cycle = 1;
    
    // Check if worst-case live objects exceed target capacity, force resize
    uint64_t occupied = old_gen_active_free - old_gen_active_start;
    uint64_t total_nursery_size = 0;
    pthread_mutex_lock(&thread_table_mutex);
    for (int i = 0; i < active_thread_count; i++) {
        if (active_threads[i] && active_threads[i]->initialized) {
            total_nursery_size += (active_threads[i]->nursery_end - active_threads[i]->nursery_start);
        }
    }
    pthread_mutex_unlock(&thread_table_mutex);

    if (occupied + total_nursery_size > old_gen_size) {
        old_gen_resize_pending = 1;
    }

    int resized = 0;
    uint64_t old_size = old_gen_size;
    uint8_t* old_inactive_to_free = NULL;
    
    if (old_gen_resize_pending) {
        uint64_t new_size = old_gen_size * 2;
        while (occupied + total_nursery_size > new_size) {
            new_size *= 2;
        }
        uint8_t* new_inactive = malloc(new_size);
        if (new_inactive) {
            old_inactive_to_free = old_gen_inactive_start;
            old_gen_inactive_start = new_inactive;
            old_gen_inactive_end = new_inactive + new_size;
            old_gen_size = new_size;
            resized = 1;
        } else {
            fprintf(stderr, "[GC-WARNING] Failed to allocate memory to double old gen size to %lu bytes\n", (unsigned long)new_size);
        }
        old_gen_resize_pending = 0;
    }
    
    // Swap Old Gen active/inactive spaces
    uint8_t* temp_start = old_gen_active_start;
    uint8_t* temp_end = old_gen_active_end;
    
    old_gen_active_start = old_gen_inactive_start;
    old_gen_active_end = old_gen_inactive_end;
    old_gen_active_free = old_gen_active_start;
    
    old_gen_inactive_start = temp_start;
    old_gen_inactive_end = temp_end;
    
    // Sync pointer validation boundaries before internal collection
    old_gen_space1 = old_gen_active_start;
    old_gen_space2 = old_gen_inactive_start;
    
    scheme_collect_garbage_internal();

    if (gc_poison == -1) {
        gc_poison = getenv("SCHEME16_GC_POISON") ? 1 : 0;
    }
    if (gc_poison == 1) {
        memset(old_gen_inactive_start, 0x55, old_gen_inactive_end - old_gen_inactive_start);
    }
    
    if (resized) {
        // Free old active space (which is now inactive after swap)
        free(old_gen_inactive_start);
        
        // Free old inactive space replaced before swap
        if (old_inactive_to_free) {
            free(old_inactive_to_free);
        }
        
        // Allocate second space of the new size
        uint8_t* new_inactive = malloc(old_gen_size);
        if (new_inactive) {
            old_gen_inactive_start = new_inactive;
            old_gen_inactive_end = new_inactive + old_gen_size;
            if (gc_poison == 1) {
                memset(old_gen_inactive_start, 0x55, old_gen_size);
            }
            
            // Sync pointer validation boundaries
            old_gen_space1 = old_gen_active_start;
            old_gen_space2 = old_gen_inactive_start;
            
            char old_sz_str[32];
            char new_sz_str[32];
            format_bytes(old_sz_str, sizeof(old_sz_str), old_size);
            format_bytes(new_sz_str, sizeof(new_sz_str), old_gen_size);
            fprintf(stderr, "[GC] Old Gen size doubled from %s to %s\n", old_sz_str, new_sz_str);
        } else {
            fprintf(stderr, "Fatal Error: Failed to allocate second space for doubled old gen of size %lu bytes\n", (unsigned long)old_gen_size);
            exit(1);
        }
    }
    
    gc_in_major_cycle = 0;
}

intptr_t scheme_collect_garbage_custom(intptr_t type, intptr_t debug_val) {
    int is_major = (type != get_symbol("minor") && type != 47); // default to major (if not 'minor and not #f)
    int is_debug = (debug_val == 111); // #t is 111
    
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
        gc_in_major_cycle = 1;
        
        uint8_t* temp_start = old_gen_active_start;
        uint8_t* temp_end = old_gen_active_end;
        
        old_gen_active_start = old_gen_inactive_start;
        old_gen_active_end = old_gen_inactive_end;
        old_gen_active_free = old_gen_active_start;
        
        old_gen_inactive_start = temp_start;
        old_gen_inactive_end = temp_end;
        
        scheme_collect_garbage_internal();
        
        gc_in_major_cycle = 0;
    } else {
        uint64_t nursery_size = nursery_end - nursery_start;
        if ((uint64_t)(old_gen_active_end - old_gen_active_free) < nursery_size) {
            if (is_debug) {
                fprintf(stderr, "[GC-DEBUG] Low Old Gen space. Escalating minor GC to Major GC...\n");
            }
            gc_in_major_cycle = 1;
            uint8_t* temp_start = old_gen_active_start;
            uint8_t* temp_end = old_gen_active_end;
            old_gen_active_start = old_gen_inactive_start;
            old_gen_active_end = old_gen_inactive_end;
            old_gen_active_free = old_gen_active_start;
            old_gen_inactive_start = temp_start;
            old_gen_inactive_end = temp_end;
            
            scheme_collect_garbage_internal();
            gc_in_major_cycle = 0;
        } else {
            scheme_collect_garbage_internal();
        }
    }
    
    asm("movq %0, %%r15" : : "r"(nursery_start));
    asm("movq %0, %%r14" : : "r"(nursery_end_effective));
    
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
    return 19; // Return tagged #<void> (0x13) so %rax contains a non-pointer immediate object
}

intptr_t scheme_execute_repl_so(const char* so_path) {
    void* handle = dlopen(so_path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        fprintf(stderr, "REPL Error: Failed to load shared library: %s\n", dlerror());
        return 79;
    }
    
    intptr_t (*entry)(void*, void*) = dlsym(handle, "scheme_entry");
    if (!entry) {
        fprintf(stderr, "REPL Error: Failed to find entry point: %s\n", dlerror());
        dlclose(handle);
        return 79;
    }
    unlink(so_path);
    
    uint64_t* so_maps = (uint64_t*)dlsym(handle, "scheme_stackmaps");
    uint64_t* so_closure_maps = (uint64_t*)dlsym(handle, "scheme_closure_maps");
    if (so_maps && dynamic_so_count < MAX_DYNAMIC_SO) {
        dynamic_so_stackmaps[dynamic_so_count] = so_maps;
        dynamic_so_closure_maps[dynamic_so_count] = so_closure_maps;
        dynamic_so_count++;
    }
    
    void* old_bottom = scheme_stack_bottom;
    intptr_t val = safe_call_scheme_entry(entry, nursery_start, nursery_end_effective);
    scheme_stack_bottom = old_bottom;
    
    return val;
}

// Profiler structures & implementation
typedef struct {
    uint32_t id;
    const char* proc_name;
    const char* type_name;
} allocation_site_t;

extern allocation_site_t scheme_allocation_sites[] __attribute__((weak));
__attribute__((weak)) int scheme_allocation_site_count = 0;

typedef struct {
    uint64_t count;
    uint64_t bytes;
} site_stats_t;

static void scan_profile_region(uint8_t* start, uint8_t* free_ptr, site_stats_t* stats, site_stats_t* unknown_stats) {
    uint8_t* ptr = start;
    while (ptr < free_ptr) {
        uint64_t header = *(uint64_t*)ptr;
        uint8_t type = header & 15;
        uint32_t payload_size = (header >> 4) & 0xFFFFFFFF;
        uint32_t asid = header >> 36;
        
        uint32_t aligned_size = (payload_size + 7) & ~7;
        
        if (type <= 12) {
            if (asid > 0 && asid <= (uint32_t)scheme_allocation_site_count) {
                stats[asid].count++;
                stats[asid].bytes += 8 + aligned_size;
            } else {
                unknown_stats->count++;
                unknown_stats->bytes += 8 + aligned_size;
            }
        }
        ptr += 8 + aligned_size;
    }
}

static int profile_dumped = 0;

void dump_heap_allocation_profile(void) {
    if (profile_dumped) {
        return;
    }
    char* env_profile = getenv("SCHEME16_HEAP_PROFILE");
    if (!env_profile || strcmp(env_profile, "1") != 0) {
        return;
    }
    if (scheme_allocation_sites == NULL || scheme_allocation_site_count == 0) {
        return;
    }
    profile_dumped = 1;
    
    site_stats_t* stats = calloc(scheme_allocation_site_count + 1, sizeof(site_stats_t));
    site_stats_t unknown_stats = {0, 0};
    
    pthread_mutex_lock(&thread_table_mutex);
    for (int i = 0; i < MAX_THREADS; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start && t->nursery_free) {
            scan_profile_region(t->nursery_start, t->nursery_free, stats, &unknown_stats);
        }
    }
    pthread_mutex_unlock(&thread_table_mutex);
    
    scan_profile_region(old_gen_active_start, old_gen_active_free, stats, &unknown_stats);
    
    uint64_t total_count = unknown_stats.count;
    uint64_t total_bytes = unknown_stats.bytes;
    for (int i = 1; i <= scheme_allocation_site_count; i++) {
        total_count += stats[i].count;
        total_bytes += stats[i].bytes;
    }
    
    printf("\n================================================================================\n");
    printf("                       SCHEME16 HEAP ALLOCATION PROFILE                         \n");
    printf("================================================================================\n");
    printf("%-5s %-30s %-12s %-12s %-12s %-8s\n", "ID", "PROCEDURE", "TYPE", "COUNT", "BYTES", "PERCENT");
    printf("--------------------------------------------------------------------------------\n");
    
    for (int i = 0; i < scheme_allocation_site_count; i++) {
        uint32_t id = scheme_allocation_sites[i].id;
        if (stats[id].count > 0) {
            double percent = total_bytes > 0 ? ((double)stats[id].bytes / total_bytes) * 100.0 : 0.0;
            printf("%-5d %-30s %-12s %-12lu %-12lu %-7.2f%%\n",
                   (int)id,
                   scheme_allocation_sites[i].proc_name ? scheme_allocation_sites[i].proc_name : "unknown",
                   scheme_allocation_sites[i].type_name ? scheme_allocation_sites[i].type_name : "unknown",
                   (unsigned long)stats[id].count,
                   (unsigned long)stats[id].bytes,
                   percent);
        }
    }
    
    if (unknown_stats.count > 0) {
        double percent = total_bytes > 0 ? ((double)unknown_stats.bytes / total_bytes) * 100.0 : 0.0;
        printf("%-5s %-30s %-12s %-12lu %-12lu %-7.2f%%\n",
               "-", "system / unknown", "mixed",
               (unsigned long)unknown_stats.count,
               (unsigned long)unknown_stats.bytes,
               percent);
    }
    
    printf("--------------------------------------------------------------------------------\n");
    printf("%-5s %-30s %-12s %-12lu %-12lu %-8s\n",
           "TOTAL", "", "",
           (unsigned long)total_count,
           (unsigned long)total_bytes,
           "100.00%");
    printf("================================================================================\n\n");
    
    free(stats);
}

void report_call_error(intptr_t val, int error_id) {
    fprintf(stderr, "\n=== SCHEME CALL ERROR (ID: %d) ===\n", error_id);
    fprintf(stderr, "Offending value (raw: %ld, hex: 0x%lx): ", (long)val, (unsigned long)val);
    print_value(val);
    fprintf(stderr, "\n");
    exit(9999);
}

int main(int argc, char** argv) {
#ifdef __linux__
    prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0);
#endif
    atexit(dump_heap_allocation_profile);
    if (offsetof(thread_t, last_scheme_rbp) != 96) {
        fprintf(stderr, "Fatal: thread_t offset of last_scheme_rbp is not 96, got %ld\n", offsetof(thread_t, last_scheme_rbp));
        exit(1);
    }
    if (offsetof(thread_t, saved_rbx) != 128) {
        fprintf(stderr, "Fatal: thread_t offset of saved_rbx is not 128, got %ld\n", offsetof(thread_t, saved_rbx));
        exit(1);
    }
    if (offsetof(thread_t, saved_r12) != 136) {
        fprintf(stderr, "Fatal: thread_t offset of saved_r12 is not 136, got %ld\n", offsetof(thread_t, saved_r12));
        exit(1);
    }
    if (offsetof(thread_t, saved_r13) != 144) {
        fprintf(stderr, "Fatal: thread_t offset of saved_r13 is not 144, got %ld\n", offsetof(thread_t, saved_r13));
        exit(1);
    }
    if (offsetof(thread_t, blocking_c_call_return_address) != 152) {
        fprintf(stderr, "Fatal: thread_t offset of blocking_c_call_return_address is not 152, got %ld\n", offsetof(thread_t, blocking_c_call_return_address));
        exit(1);
    }
    setbuf(stdout, NULL);
    global_argc = argc;
    global_argv = argv;
    uint64_t nursery_size = 16 * 1024 * 1024; // Default 16MB
    char* env_size = getenv("SCHEME16_NURSERY_SIZE");
    if (env_size) {
        nursery_size = strtoull(env_size, NULL, 10);
    }
    
    nursery_start = malloc(nursery_size);
    nursery_end = nursery_start + nursery_size;
    uint64_t safety_margin = nursery_size / 8;
    if (safety_margin > 8 * 1024 * 1024) {
        safety_margin = 8 * 1024 * 1024;
    }
    nursery_end_effective = nursery_end - safety_margin;
    
    old_gen_size = 256 * 1024 * 1024; // Default 256MB
    char* env_old_gen = getenv("SCHEME16_OLD_GEN_SIZE");
    if (env_old_gen) {
        old_gen_size = strtoull(env_old_gen, NULL, 10);
    }
    
    old_gen_space1 = malloc(old_gen_size);
    old_gen_space2 = malloc(old_gen_size);
    
    old_gen_active_start = old_gen_space1;
    old_gen_active_free = old_gen_active_start;
    old_gen_active_end = old_gen_active_start + old_gen_size;
    
    old_gen_inactive_start = old_gen_space2;
    old_gen_inactive_end = old_gen_inactive_start + old_gen_size;
    
    remembered_set = malloc(remembered_set_capacity * sizeof(intptr_t*));
    
    if (!nursery_start || !old_gen_space1 || !old_gen_space2 || !remembered_set) {
        fprintf(stderr, "Runtime Error: Failed to allocate heap.\n");
        return 1;
    }

    // Initialize multi-threading infrastructure
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&thread_table_mutex, &attr);
    pthread_mutexattr_destroy(&attr);
    
    sem_init(&suspend_ack_sem, 0, 0);
    
    extern thread_t main_thread;
    main_thread.sys_thread = pthread_self();
    main_thread.nursery_start = nursery_start;
    main_thread.nursery_end = nursery_end;
    main_thread.nursery_free = nursery_start;
    main_thread.state = THREAD_RUNNING;
    main_thread.initialized = 1;
    main_thread.thunk = 0;
    main_thread.remembered_set_ptr = &remembered_set;
    main_thread.remembered_set_count_ptr = &remembered_set_count;
    main_thread.active_syscall_buffer_ptr = &active_syscall_buffer;
    main_thread.saved_rbx = 0;
    main_thread.saved_r12 = 0;
    main_thread.saved_r13 = 0;
    main_thread.blocking_c_call_return_address = NULL;
    main_thread.exception_handler = 47; // #f
    main_thread.active_wind_handlers = 19; // '()
    main_thread.last_seen_gc_cycle = 0;
    
    current_thread_descriptor = &main_thread;
    register_thread(&main_thread);

    // Capture main thread stack bottom
    void* rbp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    scheme_stack_bottom = rbp_val;
    main_thread.stack_bottom = rbp_val;

    extern void sigusr1_handler(int sig, siginfo_t* info, void* context);
    struct sigaction sa;
    sa.sa_sigaction = sigusr1_handler;
    sa.sa_flags = SA_SIGINFO;
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGUSR1, &sa, NULL) != 0) {
        perror("Failed to set up SIGUSR1 handler");
        return 1;
    }

    extern void sigsegv_handler(int sig, siginfo_t* info, void* context);
    struct sigaction sa_segv;
    sa_segv.sa_sigaction = sigsegv_handler;
    sa_segv.sa_flags = SA_SIGINFO;
    sigemptyset(&sa_segv.sa_mask);
    if (sigaction(SIGSEGV, &sa_segv, NULL) != 0) {
        perror("Failed to set up SIGSEGV handler");
        return 1;
    }

    
#ifndef STANDALONE
    if (isatty(0) && argc == 1) {
        printf("===============================================\n");
        printf("       Scheme16 Native Self-Hosting REPL      \n");
        printf("===============================================\n");
        printf("Type Scheme expressions and press Enter.\n");
        printf("Type ,q or ,exit to quit.\n\n");
        
        char input_buf[8192];
        char self_path[1024];
        ssize_t self_len = readlink("/proc/self/exe", self_path, sizeof(self_path) - 1);
        if (self_len == -1) {
            perror("Fatal: Failed to read /proc/self/exe");
            return 1;
        }
        self_path[self_len] = '\0';
        
        while (1) {
            printf("scheme16> ");
            fflush(stdout);
            
            if (fgets(input_buf, sizeof(input_buf), stdin) == NULL) {
                printf("\nGoodbye!\n");
                break;
            }
            
            // Strip trailing whitespace
            int len = strlen(input_buf);
            while (len > 0 && (input_buf[len - 1] == '\n' || input_buf[len - 1] == '\r' || input_buf[len - 1] == ' ')) {
                input_buf[len - 1] = '\0';
                len--;
            }
            
            if (len == 0) continue;
            
            if (strcmp(input_buf, ",q") == 0 || strcmp(input_buf, ",exit") == 0) {
                printf("Goodbye!\n");
                break;
            }
            
            static int repl_counter = 0;
            repl_counter++;
            char scm_path[512];
            char s_path[512];
            char so_path[512];
            snprintf(scm_path, sizeof(scm_path), "build/repl_input_%d.scm", repl_counter);
            snprintf(s_path, sizeof(s_path), "build/repl_tmp_%d.s", repl_counter);
            snprintf(so_path, sizeof(so_path), "build/repl_tmp_%d.so", repl_counter);
            
            // Write expression to input file
            FILE* f = fopen(scm_path, "w");
            if (!f) {
                perror("Error: Failed to open input file");
                continue;
            }
            fprintf(f, "%s\n", input_buf);
            fclose(f);
            
            // Compile via current running executable
            char compile_cmd[4096];
            snprintf(compile_cmd, sizeof(compile_cmd), "SCHEME16_OLD_GEN_SIZE=67108864 SCHEME16_NURSERY_SIZE=67108864 %s < %s > %s 2>build/repl_err.log", self_path, scm_path, s_path);
            int status = system(compile_cmd);
            if (status != 0) {
                fprintf(stderr, "Error: Compilation failed:\n");
                FILE* err_f = fopen("build/repl_err.log", "r");
                if (err_f) {
                    char err_line[256];
                    while (fgets(err_line, sizeof(err_line), err_f)) {
                        fprintf(stderr, "  %s", err_line);
                    }
                    fclose(err_f);
                }
                unlink(scm_path);
                continue;
            }
            
            // Link to shared library
            char gcc_cmd[4096];
            snprintf(gcc_cmd, sizeof(gcc_cmd), "gcc -shared -fPIC -o %s %s 2>/dev/null", so_path, s_path);
            status = system(gcc_cmd);
            if (status != 0) {
                fprintf(stderr, "Error: Linker failed.\n");
                unlink(scm_path);
                unlink(s_path);
                continue;
            }
            
            // Execute shared library
            intptr_t res = scheme_execute_repl_so(so_path);
            
            // Print result
            if (res != 79) { // 79 is #<void>
                print_value(res);
                printf("\n");
            }
            
            // Clean up temporary files
            unlink(scm_path);
            unlink(s_path);
            // so_path is unlinked internally by scheme_execute_repl_so
        }
        
        dump_heap_allocation_profile();
        free(nursery_start);
        free(old_gen_space1);
        free(old_gen_space2);
        return 0;
    }
#endif
    
    int enable_auto_profile = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--profile") == 0) {
            enable_auto_profile = 1;
            break;
        }
    }
    if (enable_auto_profile) {
        scheme_start_profiler();
    }

    intptr_t val = safe_call_scheme_entry(scheme_entry, nursery_start, nursery_end_effective);
    fprintf(stderr, "=== SCHEME ENTRY RETURNED: %ld (0x%lx) ===\n", (long)val, (unsigned long)val);
    if (val != 79) {
        print_value(val);
        printf("\n");
    }
    
    if (enable_auto_profile) {
        scheme_dump_profile_report();
    }

    dump_heap_allocation_profile();
    free(nursery_start);
    free(old_gen_space1);
    free(old_gen_space2);
    return 0;
}

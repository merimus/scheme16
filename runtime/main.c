#include "runtime.h"
#include "gc.h"
#include "stackmap.h"
#include "validator.h"
#include "profiler.h"
#include "primitives.h"
#include "threads.h"


// Extern metadata and frame trackers
extern intptr_t scheme_entry(void* nursery_start, void* nursery_end);
extern uint64_t scheme_stackmaps[];
extern intptr_t* scheme_global_roots[];
__thread void* scheme_stack_bottom = NULL;
intptr_t scheme_entry_frame_size = 0;

__thread thread_t* current_thread_descriptor = NULL;
__thread int in_c_runtime = 0;
__thread int gc_pending = 0;
__thread intptr_t* volatile active_syscall_buffer = NULL;

void* k_get_scheme_stackmaps(void) {
    return (void*)scheme_stackmaps;
}

void* k_get_current_thread(void) {
    return (void*)current_thread_descriptor;
}

int64_t k_get_active_threads(void** threads_out, int64_t max_count) {
    scheme_rt_mutex_lock(&thread_table_mutex);
    if (active_thread_count == 0 && current_thread_descriptor != NULL) {
        if (max_count > 0) {
            threads_out[0] = current_thread_descriptor;
            scheme_rt_mutex_unlock(&thread_table_mutex);
            return 1;
        }
        scheme_rt_mutex_unlock(&thread_table_mutex);
        return 0;
    }
    int64_t count = 0;
    for (int i = 0; i < active_thread_count && count < max_count; i++) {
        if (active_threads[i] != NULL) {
            threads_out[count++] = active_threads[i];
        }
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
    return count;
}

int64_t k_get_scheme_entry_frame_size(void) {
    return scheme_entry_frame_size;
}

void* k_get_scheme_global_roots(void) {
    return (void*)scheme_global_roots;
}

SCHEME_OPTNONE
void* k_get_caller_frame(void) {
    void** rbp;
    __asm__ volatile("movq (%%rbp), %0" : "=r"(rbp));
    return rbp;
}

int global_argc = 0;
char** global_argv = NULL;

#define MAX_DYNAMIC_SO 1024
uint64_t* dynamic_so_stackmaps[MAX_DYNAMIC_SO];
uint64_t* dynamic_so_closure_maps[MAX_DYNAMIC_SO];
intptr_t** dynamic_so_global_roots[MAX_DYNAMIC_SO];
void* dynamic_so_text_start[MAX_DYNAMIC_SO];
void* dynamic_so_text_end[MAX_DYNAMIC_SO];
int dynamic_so_sorted[MAX_DYNAMIC_SO];
volatile uint64_t dynamic_so_epoch = 1;
int dynamic_so_count = 0;



// Profiler structures & implementation

extern allocation_site_t scheme_allocation_sites[] __attribute__((weak));
__attribute__((weak)) int scheme_allocation_site_count = 0;




void report_call_error(intptr_t val, int error_id) {
    fprintf(stderr, "\n=== SCHEME CALL ERROR (ID: %d) ===\n", error_id);
    fprintf(stderr, "Offending value (raw: %ld, hex: 0x%lx): ", (long)val, (unsigned long)val);
    print_value(val);
    fprintf(stderr, "\n");
    exit(9999);
}

void scheme_runtime_cleanup(void) {
    gc_trace_shutdown();
    gc_print_stats_summary();
    cleanup_all_native_handles();
    if (remembered_set) {
        free(remembered_set);
        remembered_set = NULL;
    }
    extern thread_t main_thread;
    if (main_thread.nursery_start) {
        free(main_thread.nursery_start);
        main_thread.nursery_start = NULL;
        nursery_start = NULL;
    } else if (nursery_start) {
        free(nursery_start);
        nursery_start = NULL;
    }
    gc_free_immix_metadata();
    if (old_gen_space1) {
        free(old_gen_space1);
        old_gen_space1 = NULL;
    }
}

int main(int argc, char** argv) {
#ifdef __linux__
    prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0);
#endif
    atexit(dump_heap_allocation_profile);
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
    
    old_gen_size = 512 * 1024 * 1024; // Default 512MB
    char* env_old_gen = getenv("SCHEME16_OLD_GEN_SIZE");
    if (env_old_gen) {
        old_gen_size = strtoull(env_old_gen, NULL, 10);
    }
    old_gen_size = (old_gen_size + IMMIX_BLOCK_SIZE - 1) & ~(IMMIX_BLOCK_SIZE - 1);
    
    old_gen_max_size = 8ULL * 1024 * 1024 * 1024; // Default 8GB max
    char* env_max_old_gen = getenv("SCHEME16_MAX_OLD_GEN_SIZE");
    if (env_max_old_gen) {
        old_gen_max_size = strtoull(env_max_old_gen, NULL, 10);
    }
    
    void* aligned_old_gen = NULL;
    if (posix_memalign(&aligned_old_gen, IMMIX_BLOCK_SIZE, old_gen_size) != 0) {
        aligned_old_gen = NULL;
    }
    old_gen_space1 = (uint8_t*)aligned_old_gen;
    
    old_gen_active_start = old_gen_space1;
    old_gen_active_free = old_gen_active_start;
    old_gen_active_end = old_gen_active_start + old_gen_size;
    
    old_gen_inactive_start = NULL;
    old_gen_inactive_end = NULL;
    
    remembered_set = malloc(remembered_set_capacity * sizeof(intptr_t*));
    
    if (!nursery_start || !old_gen_space1 || !remembered_set) {
        fprintf(stderr, "Runtime Error: Failed to allocate heap.\n");
        return 1;
    }
    gc_init_immix_heap(old_gen_active_start, old_gen_size);
    scheme_gc_init(old_gen_size, nursery_size);
    atexit(scheme_runtime_cleanup);

    // Initialize multi-threading infrastructure
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    scheme_rt_mutex_init(&thread_table_mutex, &attr);
    pthread_mutexattr_destroy(&attr);
    
    sem_init(&suspend_ack_sem, 0, 0);
    
    extern thread_t main_thread;
    main_thread.sys_thread = pthread_self();
    main_thread.nursery_start = nursery_start;
    main_thread.nursery_end = nursery_end;
    main_thread.nursery_free = nursery_start;
    main_thread.nursery_end_effective = nursery_end_effective;
    main_thread.state = THREAD_RUNNING;
    main_thread.initialized = 1;
    main_thread.thunk = 0;
    main_thread.remembered_set_ptr = &remembered_set;
    main_thread.remembered_set_count_ptr = &remembered_set_count;
    main_thread.remembered_set_base = remembered_set;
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
    sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGUSR1, &sa, NULL) != 0) {
        perror("Failed to set up SIGUSR1 handler");
        return 1;
    }
    gc_trace_init();

    extern void sigsegv_handler(int sig, siginfo_t* info, void* context);
    struct sigaction sa_segv;
    sa_segv.sa_sigaction = sigsegv_handler;
    sa_segv.sa_flags = SA_SIGINFO;
    sigemptyset(&sa_segv.sa_mask);
    if (sigaction(SIGSEGV, &sa_segv, NULL) != 0) {
        perror("Failed to set up SIGSEGV handler");
        return 1;
    }

    

    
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

    if (getenv("SCHEME16_PERF_MAP") && strcmp(getenv("SCHEME16_PERF_MAP"), "1") == 0) {
        dump_perf_map();
    }

    intptr_t val = safe_call_scheme_entry(scheme_entry, nursery_start, nursery_end_effective);
    if (getenv("SCHEME16_VERBOSE") && strcmp(getenv("SCHEME16_VERBOSE"), "1") == 0) {
        fprintf(stderr, "=== SCHEME ENTRY RETURNED: %ld (0x%lx) ===\n", (long)val, (unsigned long)val);
    }
    if (val != SCHEME_VOID_VAL) {
        print_value(val);
        printf("\n");
    }
    
    if (enable_auto_profile) {
        scheme_dump_profile_report();
    }

    dump_heap_allocation_profile();
    return 0;
}

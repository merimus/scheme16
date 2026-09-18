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

intptr_t scheme_execute_repl_so(const char* so_path) {
    void* handle = dlopen(so_path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        fprintf(stderr, "REPL Error: Failed to load shared library: %s\n", dlerror());
        return SCHEME_VOID_VAL;
    }
    
    intptr_t (*entry)(void*, void*) = dlsym(handle, "scheme_entry");
    if (!entry) {
        fprintf(stderr, "REPL Error: Failed to find entry point: %s\n", dlerror());
        dlclose(handle);
        return SCHEME_VOID_VAL;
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
    if (old_gen_space2) {
        free(old_gen_space2);
        old_gen_space2 = NULL;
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
    old_gen_space2 = NULL;
    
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
            const char* cc_env = getenv("CC");
            if (!cc_env) cc_env = "clang-19";
            char cc_cmd[4096];
            snprintf(cc_cmd, sizeof(cc_cmd), "%s -shared -fPIC -o %s %s 2>/dev/null", cc_env, so_path, s_path);
            status = system(cc_cmd);
            if (status != 0) {
                fprintf(stderr, "Error: Linker failed.\n");
                unlink(scm_path);
                unlink(s_path);
                continue;
            }
            
            // Execute shared library
            intptr_t res = scheme_execute_repl_so(so_path);
            
            // Print result
            if (res != SCHEME_VOID_VAL) {
                print_value(res);
                printf("\n");
            }
            
            // Clean up temporary files
            unlink(scm_path);
            unlink(s_path);
            // so_path is unlinked internally by scheme_execute_repl_so
        }
        
        dump_heap_allocation_profile();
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

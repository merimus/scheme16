#include "runtime.h"
#include "threads.h"
#include "gc.h"
#include "stackmap.h"
#include "validator.h"


thread_t* active_threads[MAX_THREADS];
int active_thread_count = 0;
thread_t main_thread;
scheme_rt_mutex_t thread_table_mutex = SCHEME_RT_MUTEX_INITIALIZER;

sem_t suspend_ack_sem;
scheme_rt_mutex_t resume_mutex = SCHEME_RT_MUTEX_INITIALIZER;
pthread_cond_t resume_cond = PTHREAD_COND_INITIALIZER;
volatile int gc_in_progress = 0;

static int next_thread_index = 0;

void register_thread(thread_t* t) {
    scheme_enter_blocking_call();
    scheme_rt_mutex_lock(&thread_table_mutex);
    if (active_thread_count >= MAX_THREADS) {
        fprintf(stderr, "Fatal Error: Maximum thread limit exceeded!\n");
        exit(1);
    }
    if (t == &main_thread) {
        t->thread_index = 0;
        strncpy(t->active_task_label, "main", sizeof(t->active_task_label) - 1);
        strncpy(t->active_phase_label, "coord", sizeof(t->active_phase_label) - 1);
    } else if (t->thread_index == 0) {
        t->thread_index = ++next_thread_index;
        snprintf(t->active_task_label, sizeof(t->active_task_label), "worker-%d", t->thread_index);
        strncpy(t->active_phase_label, "idle", sizeof(t->active_phase_label) - 1);
    }
    active_threads[active_thread_count++] = t;
    scheme_rt_mutex_unlock(&thread_table_mutex);
    scheme_exit_blocking_call();
}

void deregister_thread(thread_t* t) {
    scheme_enter_blocking_call();
    scheme_rt_mutex_lock(&thread_table_mutex);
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
    scheme_rt_mutex_unlock(&thread_table_mutex);
    scheme_exit_blocking_call();
}

static void sig_write_str(const char* s) {
    if (!s) return;
    size_t len = 0;
    while (s[len] != '\0') len++;
    if (len > 0) {
        ssize_t unused = write(STDERR_FILENO, s, len);
        (void)unused;
    }
}

static void sig_write_hex(uintptr_t val) {
    char buf[24];
    buf[0] = '0';
    buf[1] = 'x';
    if (val == 0) {
        buf[2] = '0';
        ssize_t unused = write(STDERR_FILENO, buf, 3);
        (void)unused;
        return;
    }
    char rev[16];
    int n = 0;
    while (val != 0 && n < 16) {
        uint8_t nib = (uint8_t)(val & 0xF);
        rev[n++] = (nib < 10) ? (char)('0' + nib) : (char)('a' + (nib - 10));
        val >>= 4;
    }
    for (int i = 0; i < n; i++) {
        buf[2 + i] = rev[n - 1 - i];
    }
    ssize_t unused = write(STDERR_FILENO, buf, (size_t)(2 + n));
    (void)unused;
}

static void sig_write_uint(uint64_t val) {
    char buf[24];
    if (val == 0) {
        buf[0] = '0';
        ssize_t unused = write(STDERR_FILENO, buf, 1);
        (void)unused;
        return;
    }
    char rev[20];
    int n = 0;
    while (val != 0 && n < 20) {
        rev[n++] = (char)('0' + (val % 10));
        val /= 10;
    }
    for (int i = 0; i < n; i++) {
        buf[i] = rev[n - 1 - i];
    }
    ssize_t unused = write(STDERR_FILENO, buf, (size_t)n);
    (void)unused;
}

static void sig_dump_stackmaps(void* rbp_val, void* rsp_val) {
    sig_write_str("--- Stackmap Dump Start ---\n");
    thread_t* t = current_thread_descriptor;
    void* stack_bottom = t ? t->stack_bottom : (void*)UINTPTR_MAX;
    void** callee_frame = (void**)rbp_val;
    if (callee_frame == NULL) {
        sig_write_str("--- Stackmap Dump End ---\n");
        return;
    }
    void** curr = (void**)callee_frame[0];
    int max_frames = 64;
    while (curr != NULL && max_frames-- > 0) {
        if ((uintptr_t)curr & 7) {
            sig_write_str("Unbound or corrupt frame pointer (unaligned): ");
            sig_write_hex((uintptr_t)curr);
            sig_write_str("\n");
            break;
        }
        if ((void*)curr < rsp_val || (void*)curr > (void*)((uintptr_t)stack_bottom + 65536)) {
            sig_write_str("Frame pointer out of bounds: ");
            sig_write_hex((uintptr_t)curr);
            sig_write_str("\n");
            break;
        }
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);
        if (sm != NULL) {
            const char* proc_name = get_procedure_debug_name(ret_addr);
            sig_write_str("Frame Safe Point RetAddr: ");
            sig_write_hex((uintptr_t)ret_addr);
            if (proc_name) {
                sig_write_str(" (");
                sig_write_str(proc_name);
                sig_write_str(")");
            }
            sig_write_str("\nActive Local Slots Count: ");
            sig_write_uint(sm->local_count);
            sig_write_str(", FrameSize: ");
            sig_write_uint(sm->frame_size_in_words);
            sig_write_str(", ArgSlots: ");
            sig_write_uint(sm->arg_count);
            sig_write_str("\n");
        }
        if (curr[0] == stack_bottom || curr[0] == NULL) {
            break;
        }
        callee_frame = curr;
        curr = (void**)curr[0];
    }
    sig_write_str("--- Stackmap Dump End ---\n");
}

void sigsegv_handler(int sig, siginfo_t* info, void* context) {
    (void)sig;
    ucontext_t* uc = (ucontext_t*)context;
    void* crashed_rbp = (void*)uc->uc_mcontext.gregs[REG_RBP];
    void* crashed_rsp = (void*)uc->uc_mcontext.gregs[REG_RSP];
    void* crashed_rip = (void*)uc->uc_mcontext.gregs[REG_RIP];

    sig_write_str("\n========================================\n");
    sig_write_str("FATAL: Segmentation Fault Intercepted!\n");
    sig_write_str("Fault Address: ");
    sig_write_hex((uintptr_t)(info ? info->si_addr : NULL));
    sig_write_str("\nFault Instruction (RIP): ");
    sig_write_hex((uintptr_t)crashed_rip);
    sig_write_str("\nCrashed RBP: ");
    sig_write_hex((uintptr_t)crashed_rbp);
    sig_write_str(", RSP: ");
    sig_write_hex((uintptr_t)crashed_rsp);
    sig_write_str("\n========================================\n");
    sig_dump_stackmaps(crashed_rbp, crashed_rsp);
    sig_write_str("========================================\n");
    signal(SIGSEGV, SIG_DFL);
    raise(SIGSEGV);
}

void sigusr1_handler(int sig, siginfo_t* info, void* context) {
    (void)sig;
    (void)info;
    (void)context;
    thread_t* self = current_thread_descriptor;
    if (!self) return;
    gc_pending = 1;
}

__attribute__((noinline)) void check_gc_pending() {
    thread_t* self = current_thread_descriptor;
    if (!self) return;
    
    scheme_rt_mutex_lock(&resume_mutex);
    if (!__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
        gc_pending = 0;
        if (self->state == THREAD_SUSPEND_PENDING) {
            self->state = THREAD_RUNNING;
        }
        scheme_rt_mutex_unlock(&resume_mutex);
        return;
    }
    if (gc_pending || self->state == THREAD_SUSPEND_PENDING) {
        gc_pending = 0;
        thread_state_t expected = THREAD_SUSPEND_PENDING;
        int need_ack = __atomic_compare_exchange_n(&self->state, &expected, THREAD_SUSPENDED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
        if (!need_ack) {
            __atomic_store_n(&self->state, THREAD_SUSPENDED, __ATOMIC_SEQ_CST);
        }
        
        // Capture register context
        void* rbp_val;
        void* rsp_val;
        asm("movq %%rbp, %0" : "=r"(rbp_val));
        asm("movq %%rsp, %0" : "=r"(rsp_val));
        self->saved_rbp = rbp_val;
        self->saved_rsp = rsp_val;
        
        if (need_ack) {
            sem_post(&suspend_ack_sem);
        }
        
        while (self->state == THREAD_SUSPENDED) {
            scheme_rt_cond_wait(&resume_cond, &resume_mutex);
        }
        scheme_rt_mutex_unlock(&resume_mutex);

        refresh_nursery_registers(self);
        self->last_seen_gc_cycle = gc_cycle_count;
    } else {
        scheme_rt_mutex_unlock(&resume_mutex);
    }
}

__attribute__((noinline)) void scheme_enter_blocking_call() {
    thread_t* self = current_thread_descriptor;
    if (!self) return;
    
    if (self->blocking_call_depth++ > 0) {
        return;
    }
    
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
    
    if (--self->blocking_call_depth > 0) {
        return;
    }
    
    scheme_rt_mutex_lock(&resume_mutex);
    while (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
        thread_state_t expected = THREAD_SUSPEND_PENDING;
        if (__atomic_compare_exchange_n(&self->state, &expected, THREAD_BLOCKED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
            sem_post(&suspend_ack_sem);
        } else {
            expected = THREAD_RUNNING;
            __atomic_compare_exchange_n(&self->state, &expected, THREAD_BLOCKED, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
        }
        scheme_rt_cond_wait(&resume_cond, &resume_mutex);
    }
    __atomic_store_n(&self->state, THREAD_RUNNING, __ATOMIC_SEQ_CST);
    
    // Clear saved context
    self->saved_rbp = NULL;
    self->saved_rsp = NULL;
    
    // Clear stale gc_pending flags to prevent self-suspension after GC completes
    gc_pending = 0;
    
    scheme_rt_mutex_unlock(&resume_mutex);

    if (self->last_seen_gc_cycle != gc_cycle_count) {
        refresh_nursery_registers(self);
        self->last_seen_gc_cycle = gc_cycle_count;
    }
}

void suspend_all_threads() {
    scheme_rt_mutex_lock(&thread_table_mutex);
    scheme_rt_mutex_lock(&resume_mutex);
    __atomic_store_n(&gc_in_progress, 1, __ATOMIC_SEQ_CST);
    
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
    scheme_rt_mutex_unlock(&resume_mutex);
    
    for (int i = 0; i < targets; i++) {
        sem_wait(&suspend_ack_sem);
    }
}

void resume_all_threads() {
    scheme_rt_mutex_lock(&resume_mutex);
    __atomic_store_n(&gc_in_progress, 0, __ATOMIC_SEQ_CST);
    
    thread_t* self = current_thread_descriptor;
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t != self && t->initialized && t->state == THREAD_SUSPENDED) {
            t->state = THREAD_RUNNING;
        }
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
    
    pthread_cond_broadcast(&resume_cond);
    scheme_rt_mutex_unlock(&resume_mutex);
}

void* scheme_thread_entry(void* arg) {
    thread_t* self = (thread_t*)arg;
    current_thread_descriptor = self;
    
    uint64_t nursery_size = 16 * 1024 * 1024; // 16MB default
    char* env_size = getenv("SCHEME16_NURSERY_SIZE");
    if (env_size) {
        nursery_size = strtoull(env_size, NULL, 10);
    }
    
    nursery_start = gc_acquire_nursery_buffer(nursery_size);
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
    self->nursery_end_effective = nursery_end_effective;
    self->remembered_set_ptr = &remembered_set;
    self->remembered_set_count_ptr = &remembered_set_count;
    self->active_syscall_buffer_ptr = &active_syscall_buffer;
    self->remembered_set_base = remembered_set;
    self->last_seen_gc_cycle = gc_cycle_count;
    
    r15 = nursery_start;
    r14 = nursery_end_effective;
    
    void* rbp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    extern __thread void* scheme_stack_bottom;
    scheme_stack_bottom = rbp_val;
    self->stack_bottom = rbp_val;
    
    scheme_rt_mutex_lock(&thread_table_mutex);
    self->state = THREAD_BLOCKED;
    self->initialized = 1;
    scheme_rt_mutex_unlock(&thread_table_mutex);

    scheme_rt_mutex_lock(&resume_mutex);
    while (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
        scheme_rt_cond_wait(&resume_cond, &resume_mutex);
    }
    scheme_rt_mutex_unlock(&resume_mutex);

    __atomic_store_n(&self->state, THREAD_RUNNING, __ATOMIC_SEQ_CST);
    
    self->result = call_scheme_procedure(self->thunk);
    self->stack_bottom = NULL;
    self->last_scheme_rbp = NULL;
    self->blocking_c_call_return_address = NULL;

    // Promote self->result (and any remaining young objects) to Old Gen so nursery is 100% empty on exit
    if (self->nursery_free > self->nursery_start || r15 > self->nursery_start || remembered_set_count > 0) {
        scheme_collect_garbage_local_with_roots(self, NULL, 0);
    }
    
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
    // Promote parent thread's nursery so thunk (and any shared young objects) reside in Old Gen
    thread_t* self = current_thread_descriptor;
    if (self && self->nursery_start && r15 > self->nursery_start) {
        scheme_collect_garbage_local_with_roots(self, &thunk, 1);
    }

    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        scheme_collect_garbage_local_with_roots(self, &thunk, 1);
        free_ptr = r15;
        if (free_ptr + 24 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in thread allocation!\n");
            exit(1);
        }
    }
    
    thread_t* t = calloc(1, sizeof(thread_t));
    if (!t) {
        fprintf(stderr, "Fatal: Out of memory in thread allocation!\n");
        exit(1);
    }
    t->sys_thread = 0;
    t->state = THREAD_SUSPENDED;
    t->thunk = thunk;
    t->result = SCHEME_FALSE_VAL;
    t->stack_bottom = NULL;
    t->saved_rbp = NULL;
    t->saved_rsp = NULL;
    t->initialized = 0;
    t->saved_rbx = 0;
    t->saved_r12 = 0;
    t->saved_r13 = 0;
    t->blocking_c_call_return_address = NULL;
    t->exception_handler = SCHEME_FALSE_VAL;
    t->active_wind_handlers = SCHEME_NIL_VAL;
    t->last_seen_gc_cycle = gc_cycle_count;
    
    register_thread(t);
    
    *(uint64_t*)free_ptr = MAKE_HEADER(16, TYPE_THREAD, asid);
    *(thread_t**)(free_ptr + 8) = t;
    *(intptr_t*)(free_ptr + 16) = thunk;
    
    r15 = free_ptr + 24;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_thread_start(intptr_t thread_obj) {
    thread_t* t = *(thread_t**)UNTAG_HEAP_PTR(thread_obj);
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 64 * 1024 * 1024);
    int rc = pthread_create(&t->sys_thread, &attr, scheme_thread_entry, t);
    pthread_attr_destroy(&attr);
    if (rc != 0) {
        fprintf(stderr, "Fatal Error: Failed to create pthread!\n");
        exit(1);
    }
    return thread_obj;
}

intptr_t scheme_thread_yield() {
    sched_yield();
    return SCHEME_VOID_VAL;
}

intptr_t scheme_thread_join(intptr_t thread_obj) {
    thread_t* t = *(thread_t**)UNTAG_HEAP_PTR(thread_obj);
    pthread_join(t->sys_thread, NULL);

    gc_retire_thread_nursery(t);
    intptr_t res = t->result;
    if (t->remembered_set_base) {
        free(t->remembered_set_base);
    }
    if (t->local_scan_worklist) {
        free(t->local_scan_worklist);
    }

    deregister_thread(t);
    free(t);
    return res;
}

typedef enum {
    HANDLE_MUTEX,
    HANDLE_CONDVAR
} native_handle_type_t;

typedef struct native_handle_entry {
    native_handle_type_t type;
    void* ptr;
    uint64_t last_seen_gc_cycle;
    struct native_handle_entry* next;
} native_handle_entry_t;

static native_handle_entry_t* native_handles_head GUARDED_BY(thread_table_mutex) = NULL;

static void register_native_handle(native_handle_type_t type, void* ptr) {
    native_handle_entry_t* entry = (native_handle_entry_t*)malloc(sizeof(native_handle_entry_t));
    if (!entry) {
        fprintf(stderr, "Fatal: Out of memory registering native handle!\n");
        exit(1);
    }
    entry->type = type;
    entry->ptr = ptr;
    entry->last_seen_gc_cycle = 0;
    
    scheme_rt_mutex_lock(&thread_table_mutex);
    entry->next = native_handles_head;
    native_handles_head = entry;
    scheme_rt_mutex_unlock(&thread_table_mutex);
}

static void unregister_native_handle(void* ptr) {
    scheme_rt_mutex_lock(&thread_table_mutex);
    native_handle_entry_t** curr = &native_handles_head;
    while (*curr) {
        if ((*curr)->ptr == ptr) {
            native_handle_entry_t* to_free = *curr;
            *curr = (*curr)->next;
            free(to_free);
            break;
        }
        curr = &(*curr)->next;
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
}

void mark_native_handle_live(void* ptr) REQUIRES(thread_table_mutex) {
    native_handle_entry_t* curr = native_handles_head;
    while (curr) {
        if (curr->ptr == ptr) {
            curr->last_seen_gc_cycle = gc_cycle_count;
            break;
        }
        curr = curr->next;
    }
}

void sweep_native_handles(uint64_t current_cycle) REQUIRES(thread_table_mutex) {
    native_handle_entry_t** curr = &native_handles_head;
    while (*curr) {
        native_handle_entry_t* entry = *curr;
        if (entry->last_seen_gc_cycle != current_cycle) {
            *curr = entry->next;
            if (entry->type == HANDLE_MUTEX) {
                pthread_mutex_destroy((pthread_mutex_t*)entry->ptr);
            } else {
                pthread_cond_destroy((pthread_cond_t*)entry->ptr);
            }
            free(entry->ptr);
            free(entry);
        } else {
            curr = &entry->next;
        }
    }
}

void cleanup_all_native_handles(void) {
    scheme_rt_mutex_lock(&thread_table_mutex);
    native_handle_entry_t* curr = native_handles_head;
    native_handles_head = NULL;
    while (curr) {
        native_handle_entry_t* next = curr->next;
        if (curr->type == HANDLE_MUTEX) {
            pthread_mutex_destroy((pthread_mutex_t*)curr->ptr);
        } else {
            pthread_cond_destroy((pthread_cond_t*)curr->ptr);
        }
        free(curr->ptr);
        free(curr);
        curr = next;
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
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
    if (!m) {
        fprintf(stderr, "Fatal: Out of memory in mutex allocation!\n");
        exit(1);
    }
    pthread_mutex_init(m, NULL);
    register_native_handle(HANDLE_MUTEX, m);
    
    *(uint64_t*)free_ptr = MAKE_HEADER(8, TYPE_MUTEX, asid);
    *(pthread_mutex_t**)(free_ptr + 8) = m;
    
    r15 = free_ptr + 16;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_mutex_lock(intptr_t mutex_obj) {
    pthread_mutex_t* m = *(pthread_mutex_t**)UNTAG_HEAP_PTR(mutex_obj);
    if (!m) {
        fprintf(stderr, "Runtime Error: Attempt to lock destroyed mutex!\n");
        exit(1);
    }
    pthread_mutex_lock(m);
    return SCHEME_TRUE_VAL;
}

intptr_t scheme_mutex_unlock(intptr_t mutex_obj) {
    thread_t* self = current_thread_descriptor;
    if (self && ((r15 > self->nursery_start) || (self->nursery_free > self->nursery_start) || remembered_set_count > 0)) {
        scheme_collect_garbage_local_with_roots(self, &mutex_obj, 1);
    }
    pthread_mutex_t* m = *(pthread_mutex_t**)UNTAG_HEAP_PTR(mutex_obj);
    if (!m) {
        fprintf(stderr, "Runtime Error: Attempt to unlock destroyed mutex!\n");
        exit(1);
    }
    pthread_mutex_unlock(m);
    return SCHEME_TRUE_VAL;
}

intptr_t scheme_sys_mutex_destroy(intptr_t mutex_obj) {
    if ((mutex_obj & HEAP_PTR_MASK) != HEAP_PTR_TAG) return SCHEME_FALSE_VAL;
    pthread_mutex_t** m_ptr = (pthread_mutex_t**)UNTAG_HEAP_PTR(mutex_obj);
    if (*m_ptr) {
        pthread_mutex_t* m = *m_ptr;
        *m_ptr = NULL;
        unregister_native_handle(m);
        pthread_mutex_destroy(m);
        free(m);
    }
    return SCHEME_TRUE_VAL;
}

intptr_t scheme_sys_condvar_make(uint64_t asid) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 16 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 16 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in condvar allocation!\n");
            exit(1);
        }
    }

    pthread_cond_t* cv = malloc(sizeof(pthread_cond_t));
    if (!cv) {
        fprintf(stderr, "Fatal: Out of memory in condvar allocation!\n");
        exit(1);
    }
    pthread_cond_init(cv, NULL);
    register_native_handle(HANDLE_CONDVAR, cv);

    *(uint64_t*)free_ptr = MAKE_HEADER(8, TYPE_CONDVAR, asid);
    *(pthread_cond_t**)(free_ptr + 8) = cv;

    r15 = free_ptr + 16;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_sys_condvar_wait(intptr_t cond_obj, intptr_t mutex_obj) {
    thread_t* self = current_thread_descriptor;
    if (self && ((r15 > self->nursery_start) || (self->nursery_free > self->nursery_start) || remembered_set_count > 0)) {
        scheme_exit_blocking_call();
        intptr_t roots[2] = { cond_obj, mutex_obj };
        scheme_collect_garbage_local_with_roots(self, roots, 2);
        cond_obj = roots[0];
        mutex_obj = roots[1];
        scheme_enter_blocking_call();
    }
    pthread_cond_t* cv = *(pthread_cond_t**)UNTAG_HEAP_PTR(cond_obj);
    pthread_mutex_t* m = *(pthread_mutex_t**)UNTAG_HEAP_PTR(mutex_obj);
    if (!cv || !m) {
        fprintf(stderr, "Runtime Error: Attempt to wait on destroyed condition variable or mutex!\n");
        exit(1);
    }
    pthread_cond_wait(cv, m);
    return SCHEME_TRUE_VAL;
}

intptr_t scheme_sys_condvar_signal(intptr_t cond_obj) {
    if (remembered_set_count > 0) {
        scheme_collect_garbage_local_with_roots(current_thread_descriptor, &cond_obj, 1);
    }
    pthread_cond_t* cv = *(pthread_cond_t**)UNTAG_HEAP_PTR(cond_obj);
    if (!cv) {
        fprintf(stderr, "Runtime Error: Attempt to signal destroyed condition variable!\n");
        exit(1);
    }
    pthread_cond_signal(cv);
    return SCHEME_TRUE_VAL;
}

intptr_t scheme_sys_condvar_broadcast(intptr_t cond_obj) {
    if (remembered_set_count > 0) {
        scheme_collect_garbage_local_with_roots(current_thread_descriptor, &cond_obj, 1);
    }
    pthread_cond_t* cv = *(pthread_cond_t**)UNTAG_HEAP_PTR(cond_obj);
    if (!cv) {
        fprintf(stderr, "Runtime Error: Attempt to broadcast destroyed condition variable!\n");
        exit(1);
    }
    pthread_cond_broadcast(cv);
    return SCHEME_TRUE_VAL;
}

intptr_t scheme_sys_condvar_destroy(intptr_t cond_obj) {
    if ((cond_obj & HEAP_PTR_MASK) != HEAP_PTR_TAG) return SCHEME_FALSE_VAL;
    pthread_cond_t** cv_ptr = (pthread_cond_t**)UNTAG_HEAP_PTR(cond_obj);
    if (*cv_ptr) {
        pthread_cond_t* cv = *cv_ptr;
        *cv_ptr = NULL;
        unregister_native_handle(cv);
        pthread_cond_destroy(cv);
        free(cv);
    }
    return SCHEME_TRUE_VAL;
}

#include "runtime.h"
#include "stackmap.h"

static stackmap_entry_t** sorted_stackmap_ptrs = NULL;
static uint64_t sorted_stackmap_count = 0;

extern const uint64_t scheme_debug_symbols_count __attribute__((weak));
extern const scheme_debug_symbol_entry_t scheme_debug_symbol_table[] __attribute__((weak));

static const scheme_debug_symbol_entry_t** sorted_debug_symbol_ptrs = NULL;
static uint64_t sorted_debug_symbol_count = 0;

static int compare_stackmap_ptrs(const void* a, const void* b) {
    const stackmap_entry_t* sm_a = *(const stackmap_entry_t**)a;
    const stackmap_entry_t* sm_b = *(const stackmap_entry_t**)b;
    if ((uintptr_t)sm_a->label < (uintptr_t)sm_b->label) return -1;
    if ((uintptr_t)sm_a->label > (uintptr_t)sm_b->label) return 1;
    return 0;
}

static int compare_debug_symbol_ptrs(const void* a, const void* b) {
    const scheme_debug_symbol_entry_t* ds_a = *(const scheme_debug_symbol_entry_t* const*)a;
    const scheme_debug_symbol_entry_t* ds_b = *(const scheme_debug_symbol_entry_t* const*)b;
    if ((uintptr_t)ds_a->proc_addr < (uintptr_t)ds_b->proc_addr) return -1;
    if ((uintptr_t)ds_a->proc_addr > (uintptr_t)ds_b->proc_addr) return 1;
    return 0;
}

static pthread_once_t stackmap_init_once = PTHREAD_ONCE_INIT;

static void do_init_stackmap_index(void) {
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
    if (&scheme_debug_symbols_count != NULL && scheme_debug_symbols_count > 0) {
        uint64_t dbg_count = scheme_debug_symbols_count;
        const scheme_debug_symbol_entry_t** dbg_ptrs =
            (const scheme_debug_symbol_entry_t**)malloc(dbg_count * sizeof(scheme_debug_symbol_entry_t*));
        if (dbg_ptrs) {
            for (uint64_t i = 0; i < dbg_count; i++) {
                dbg_ptrs[i] = &scheme_debug_symbol_table[i];
            }
            qsort(dbg_ptrs, dbg_count, sizeof(scheme_debug_symbol_entry_t*), compare_debug_symbol_ptrs);
            sorted_debug_symbol_count = dbg_count;
            sorted_debug_symbol_ptrs = dbg_ptrs;
        }
    }
}

static inline void init_stackmap_index_if_needed(void) {
    pthread_once(&stackmap_init_once, do_init_stackmap_index);
}

#define SM_CACHE_SIZE 64
#define SM_CACHE_NEGATIVE_SENTINEL ((stackmap_entry_t*)1)
typedef struct {
    void* label;
    stackmap_entry_t* entry;
    uint64_t epoch;
} sm_cache_slot_t;
static __thread sm_cache_slot_t sm_cache[SM_CACHE_SIZE];

static scheme_rt_mutex_t debug_sym_mutex = SCHEME_RT_MUTEX_INITIALIZER;

void scheme_register_module_debug_symbols(const scheme_debug_symbol_entry_t* syms, uint64_t count) EXCLUDES(debug_sym_mutex) {
    if (!syms || count == 0) return;
    init_stackmap_index_if_needed();
    scheme_rt_mutex_lock(&debug_sym_mutex);
    uint64_t old_count = sorted_debug_symbol_count;
    uint64_t new_count = old_count + count;
    const scheme_debug_symbol_entry_t** new_ptrs =
        (const scheme_debug_symbol_entry_t**)realloc(sorted_debug_symbol_ptrs, new_count * sizeof(scheme_debug_symbol_entry_t*));
    if (new_ptrs) {
        for (uint64_t i = 0; i < count; i++) {
            new_ptrs[old_count + i] = &syms[i];
        }
        qsort(new_ptrs, new_count, sizeof(scheme_debug_symbol_entry_t*), compare_debug_symbol_ptrs);
        sorted_debug_symbol_ptrs = new_ptrs;
        sorted_debug_symbol_count = new_count;
    }
    scheme_rt_mutex_unlock(&debug_sym_mutex);
}

const char* get_procedure_debug_name(void* ret_addr) {
    init_stackmap_index_if_needed();
    uintptr_t target_ip = (uintptr_t)ret_addr;
    if (sorted_debug_symbol_ptrs && sorted_debug_symbol_count > 0) {
        int64_t lo = 0;
        int64_t hi = (int64_t)sorted_debug_symbol_count - 1;
        int64_t best_idx = -1;
        while (lo <= hi) {
            int64_t mid = lo + ((hi - lo) >> 1);
            uintptr_t addr = (uintptr_t)sorted_debug_symbol_ptrs[mid]->proc_addr;
            if (addr <= target_ip) {
                best_idx = mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        return (best_idx >= 0) ? sorted_debug_symbol_ptrs[best_idx]->orig_name : NULL;
    }
    return NULL;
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

stackmap_entry_t* get_stackmap_entry(void* ret_addr) {
    uintptr_t hash = (((uintptr_t)ret_addr) >> 3) & (SM_CACHE_SIZE - 1);
    uint64_t cur_epoch = __atomic_load_n(&dynamic_so_epoch, __ATOMIC_ACQUIRE);
    if (sm_cache[hash].label == ret_addr && sm_cache[hash].entry != NULL) {
        uint64_t ep = sm_cache[hash].epoch;
        if (ep == 0 || ep == cur_epoch) {
            return (sm_cache[hash].entry == SM_CACHE_NEGATIVE_SENTINEL) ? NULL : sm_cache[hash].entry;
        }
    }
    
    init_stackmap_index_if_needed();
    
    if (sorted_stackmap_count > 0) {
        stackmap_entry_t dummy;
        dummy.label = ret_addr;
        stackmap_entry_t* dummy_ptr = &dummy;
        stackmap_entry_t** res = (stackmap_entry_t**)bsearch(&dummy_ptr, sorted_stackmap_ptrs, sorted_stackmap_count, sizeof(stackmap_entry_t*), compare_stackmap_ptrs);
        if (res) {
            sm_cache[hash].label = ret_addr;
            sm_cache[hash].entry = *res;
            sm_cache[hash].epoch = 0;
            return *res;
        }
    }
    
    int dyn_count = __atomic_load_n(&dynamic_so_count, __ATOMIC_ACQUIRE);
    if (dyn_count > MAX_DYNAMIC_SO) dyn_count = MAX_DYNAMIC_SO;
    for (int j = 0; j < dyn_count; j++) {
        uint64_t* maps = __atomic_load_n(&dynamic_so_stackmaps[j], __ATOMIC_ACQUIRE);
        if (!maps) continue;
        void* t_start = __atomic_load_n(&dynamic_so_text_start[j], __ATOMIC_ACQUIRE);
        void* t_end = __atomic_load_n(&dynamic_so_text_end[j], __ATOMIC_ACQUIRE);
        if (t_start != NULL && (ret_addr < t_start || ret_addr >= t_end)) {
            continue;
        }
        uint64_t dynamic_count = maps[0];
        stackmap_entry_t* d_entries = (stackmap_entry_t*)&maps[1];
        if (__atomic_load_n(&dynamic_so_sorted[j], __ATOMIC_ACQUIRE)) {
            int64_t lo = 0;
            int64_t hi = (int64_t)dynamic_count - 1;
            while (lo <= hi) {
                int64_t mid = lo + ((hi - lo) >> 1);
                uintptr_t mid_addr = (uintptr_t)d_entries[mid].label;
                if (mid_addr == (uintptr_t)ret_addr) {
                    sm_cache[hash].label = ret_addr;
                    sm_cache[hash].entry = &d_entries[mid];
                    sm_cache[hash].epoch = cur_epoch;
                    return &d_entries[mid];
                } else if (mid_addr < (uintptr_t)ret_addr) {
                    lo = mid + 1;
                } else {
                    hi = mid - 1;
                }
            }
        } else {
            for (uint64_t i = 0; i < dynamic_count; i++) {
                if (d_entries[i].label == ret_addr) {
                    sm_cache[hash].label = ret_addr;
                    sm_cache[hash].entry = &d_entries[i];
                    sm_cache[hash].epoch = cur_epoch;
                    return &d_entries[i];
                }
            }
        }
    }
    
    sm_cache[hash].label = ret_addr;
    sm_cache[hash].entry = SM_CACHE_NEGATIVE_SENTINEL;
    sm_cache[hash].epoch = cur_epoch;
    return NULL; // Not found
}

void scheme_trigger_stackmap_dump_explicit(void* rbp_val, void* rsp_val) {
    printf("--- Stackmap Dump Start ---\n");
    
    thread_t* t = current_thread_descriptor;
    void* stack_bottom = t ? ((t->ffi_depth > 0 && t->ffi_depth <= 16 && t->ffi_entry_bottom_rbp[t->ffi_depth - 1])
                              ? t->ffi_entry_bottom_rbp[t->ffi_depth - 1]
                              : t->stack_bottom)
                           : (void*)UINTPTR_MAX;
    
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
            
            for (uint64_t j = 0; j < sm->local_count; j++) {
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

SCHEME_OPTNONE
void scheme_trigger_stackmap_dump() {
    void* rbp_val;
    void* rsp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    asm("movq %%rsp, %0" : "=r"(rsp_val));
    scheme_trigger_stackmap_dump_explicit(rbp_val, rsp_val);
}

#include "runtime.h"
#include "stackmap.h"

static stackmap_entry_t** sorted_stackmap_ptrs = NULL;
static uint64_t sorted_stackmap_count = 0;

static int compare_stackmap_ptrs(const void* a, const void* b) {
    const stackmap_entry_t* sm_a = *(const stackmap_entry_t**)a;
    const stackmap_entry_t* sm_b = *(const stackmap_entry_t**)b;
    if ((uintptr_t)sm_a->label < (uintptr_t)sm_b->label) return -1;
    if ((uintptr_t)sm_a->label > (uintptr_t)sm_b->label) return 1;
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
}

static inline void init_stackmap_index_if_needed(void) {
    pthread_once(&stackmap_init_once, do_init_stackmap_index);
}

#define SM_CACHE_SIZE 64
typedef struct {
    void* label;
    stackmap_entry_t* entry;
    uint64_t epoch;
} sm_cache_slot_t;
static __thread sm_cache_slot_t sm_cache[SM_CACHE_SIZE];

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

stackmap_entry_t* get_stackmap_entry(void* ret_addr) {
    uintptr_t hash = (((uintptr_t)ret_addr) >> 3) & (SM_CACHE_SIZE - 1);
    if (sm_cache[hash].label == ret_addr && sm_cache[hash].entry != NULL) {
        uint64_t ep = sm_cache[hash].epoch;
        if (ep == 0 || ep == __atomic_load_n(&dynamic_so_epoch, __ATOMIC_ACQUIRE)) {
            return sm_cache[hash].entry;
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
    
    uint64_t cur_epoch = __atomic_load_n(&dynamic_so_epoch, __ATOMIC_ACQUIRE);
    int dyn_count = __atomic_load_n(&dynamic_so_count, __ATOMIC_ACQUIRE);
    if (dyn_count > MAX_DYNAMIC_SO) dyn_count = MAX_DYNAMIC_SO;
    for (int j = 0; j < dyn_count; j++) {
        uint64_t* maps = __atomic_load_n(&dynamic_so_stackmaps[j], __ATOMIC_ACQUIRE);
        if (!maps) continue;
        uint64_t dynamic_count = maps[0];
        stackmap_entry_t* d_entries = (stackmap_entry_t*)&maps[1];
        for (uint64_t i = 0; i < dynamic_count; i++) {
            if (d_entries[i].label == ret_addr) {
                sm_cache[hash].label = ret_addr;
                sm_cache[hash].entry = &d_entries[i];
                sm_cache[hash].epoch = cur_epoch;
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

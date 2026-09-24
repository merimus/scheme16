#include "runtime.h"
#include "gc.h"
#include "threads.h"
#include "jit.h"
#include <sys/mman.h>
#include <sys/resource.h>
#include <dlfcn.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

extern intptr_t scheme_entry_frame_size;

intptr_t scheme_get_peak_rss_kb(void) {
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        return (intptr_t)ru.ru_maxrss;
    }
    return 0;
}

intptr_t scheme_get_current_rss_kb(void) {
    FILE* fp = fopen("/proc/self/statm", "r");
    if (!fp) return 0;
    unsigned long size = 0, resident = 0;
    int n = fscanf(fp, "%lu %lu", &size, &resident);
    fclose(fp);
    if (n == 2) {
        return (intptr_t)(resident * (sysconf(_SC_PAGESIZE) / 1024));
    }
    return 0;
}

static inline const char* scheme_str_ptr(intptr_t s) {
    return (const char*)UNTAG_HEAP_PTR(s);
}

static intptr_t resolve_tls_tpoff(const char* name) {
    intptr_t tp = (intptr_t)__builtin_thread_pointer();
    if (strcmp(name, "gc_pending") == 0) return (intptr_t)&gc_pending - tp;
    if (strcmp(name, "current_thread_descriptor") == 0) return (intptr_t)&current_thread_descriptor - tp;
    if (strcmp(name, "in_c_runtime") == 0) return (intptr_t)&in_c_runtime - tp;
    if (strcmp(name, "nursery_start") == 0) return (intptr_t)&nursery_start - tp;
    if (strcmp(name, "nursery_end") == 0) return (intptr_t)&nursery_end - tp;
    if (strcmp(name, "nursery_end_effective") == 0) return (intptr_t)&nursery_end_effective - tp;
    if (strcmp(name, "scheme_stack_bottom") == 0) return (intptr_t)&scheme_stack_bottom - tp;
    if (strcmp(name, "active_syscall_buffer") == 0) return (intptr_t)&active_syscall_buffer - tp;
    if (strcmp(name, "remembered_set") == 0) return (intptr_t)&remembered_set - tp;
    if (strcmp(name, "remembered_set_count") == 0) return (intptr_t)&remembered_set_count - tp;
    if (strcmp(name, "remembered_set_capacity") == 0) return (intptr_t)&remembered_set_capacity - tp;
    fprintf(stderr, "JIT Error: Unknown TLS symbol '%s'\n", name);
    exit(1);
}

static scheme_rt_mutex_t jit_slot_mutex = SCHEME_RT_MUTEX_INITIALIZER;
static int dynamic_so_free_slots[MAX_DYNAMIC_SO] GUARDED_BY(jit_slot_mutex);
static int dynamic_so_free_count GUARDED_BY(jit_slot_mutex) = 0;

#define EXT_SYM_CACHE_SIZE 512
typedef struct {
    char name[64];
    void* addr;
} ext_sym_cache_entry_t;

static ext_sym_cache_entry_t ext_sym_cache[EXT_SYM_CACHE_SIZE];

static uint64_t fnv1a_str_hash(const char* s);

static void* resolve_external_symbol(const char* name) EXCLUDES(jit_slot_mutex) {
    if (strcmp(name, "scheme_entry_frame_size") == 0) {
        if (current_thread_descriptor) {
            return (void*)&current_thread_descriptor->entry_frame_size;
        }
        return (void*)&scheme_entry_frame_size;
    }
    size_t len = strlen(name);
    uint32_t base_idx = 0;
    if (len < sizeof(ext_sym_cache[0].name)) {
        base_idx = (uint32_t)fnv1a_str_hash(name) & (EXT_SYM_CACHE_SIZE - 1);
        for (uint32_t p = 0; p < 8; p++) {
            uint32_t slot = (base_idx + p) & (EXT_SYM_CACHE_SIZE - 1);
            void* cached = __atomic_load_n(&ext_sym_cache[slot].addr, __ATOMIC_ACQUIRE);
            if (!cached) break;
            if (strcmp(ext_sym_cache[slot].name, name) == 0) {
                return cached;
            }
        }
    }
    void* addr = NULL;
    if (strcmp(name, "old_gen_active_start") == 0) addr = (void*)&old_gen_active_start;
    else if (strcmp(name, "old_gen_active_end") == 0) addr = (void*)&old_gen_active_end;
    else if (strcmp(name, "gc_card_table_biased") == 0) addr = (void*)&gc_card_table_biased;
    else addr = dlsym(RTLD_DEFAULT, name);
    if (!addr) {
        fprintf(stderr, "JIT Error: Undefined symbol '%s': %s\n", name, dlerror());
        exit(1);
    }
    if (len < sizeof(ext_sym_cache[0].name)) {
        scheme_rt_mutex_lock(&jit_slot_mutex);
        for (uint32_t p = 0; p < 8; p++) {
            uint32_t slot = (base_idx + p) & (EXT_SYM_CACHE_SIZE - 1);
            void* existing = __atomic_load_n(&ext_sym_cache[slot].addr, __ATOMIC_RELAXED);
            if (!existing) {
                memcpy(ext_sym_cache[slot].name, name, len + 1);
                __atomic_store_n(&ext_sym_cache[slot].addr, addr, __ATOMIC_RELEASE);
                break;
            } else if (strcmp(ext_sym_cache[slot].name, name) == 0) {
                break;
            }
        }
        scheme_rt_mutex_unlock(&jit_slot_mutex);
    }
    return addr;
}

static int acquire_dynamic_so_slot(void) EXCLUDES(jit_slot_mutex) {
    scheme_rt_mutex_lock(&jit_slot_mutex);
    int slot = -1;
    if (dynamic_so_free_count > 0) {
        dynamic_so_free_count--;
        slot = dynamic_so_free_slots[dynamic_so_free_count];
    } else {
        int next = __atomic_fetch_add(&dynamic_so_count, 1, __ATOMIC_ACQ_REL);
        if (next < MAX_DYNAMIC_SO) {
            slot = next;
        }
    }
    scheme_rt_mutex_unlock(&jit_slot_mutex);
    return slot;
}

static void release_dynamic_so_slot(int slot) EXCLUDES(jit_slot_mutex) {
    if (slot < 0 || slot >= MAX_DYNAMIC_SO) return;
    __atomic_add_fetch(&dynamic_so_epoch, 1, __ATOMIC_SEQ_CST);
    scheme_rt_mutex_lock(&jit_slot_mutex);
    if (dynamic_so_free_count < MAX_DYNAMIC_SO) {
        dynamic_so_free_slots[dynamic_so_free_count++] = slot;
    }
    scheme_rt_mutex_unlock(&jit_slot_mutex);
}

void scheme_register_static_module(const scheme_module_descriptor_t* mod) EXCLUDES(jit_slot_mutex) {
    if (!mod) return;
    int slot = acquire_dynamic_so_slot();
    if (slot >= 0 && slot < MAX_DYNAMIC_SO) {
        __atomic_store_n(&dynamic_so_text_start[slot], mod->text_start, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_text_end[slot], mod->text_end, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_sorted[slot], 0, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_stackmaps[slot], mod->stackmaps, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_closure_maps[slot], mod->closure_maps, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_global_roots[slot], mod->global_roots, __ATOMIC_RELEASE);
        __atomic_add_fetch(&dynamic_so_epoch, 1, __ATOMIC_SEQ_CST);
    }
    if (mod->debug_symbols && mod->debug_symbols_count > 0) {
        scheme_register_module_debug_symbols(mod->debug_symbols, mod->debug_symbols_count);
    }
}

static int evacuate_jit_arena_value(intptr_t* slot_ptr, uint8_t* arena_start, uint8_t* arena_end, int depth) REQUIRES(thread_table_mutex) {
    if (depth > 64) return 0;
    int has_closure = 0;
    int max_spine_steps = 1048576;
    while (max_spine_steps-- > 0) {
        intptr_t val = *slot_ptr;
        if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
            break;
        }
        uint8_t* payload_ptr = (uint8_t*)(val - HEAP_PTR_TAG);
        uint8_t* hdr_ptr = payload_ptr - 8;
        uint64_t header = *(uint64_t*)hdr_ptr;
        uint64_t type = header & HEAP_TYPE_MASK;

        if (type == TYPE_CLOSURE) {
            uintptr_t code_addr = ((uintptr_t*)payload_ptr)[0];
            if ((hdr_ptr >= arena_start && hdr_ptr < arena_end) ||
                ((uint8_t*)code_addr >= arena_start && (uint8_t*)code_addr < arena_end)) {
                has_closure = 1;
            }
            break;
        }

        if (hdr_ptr >= arena_start && hdr_ptr < arena_end) {
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);
            uint64_t alloc_bytes = get_object_alloc_size(type, payload_size);
            uint64_t total_bytes = alloc_bytes + 8;

            uint8_t* new_hdr = immix_allocate_old_gen(total_bytes);
            memcpy(new_hdr, hdr_ptr, total_bytes);
            uintptr_t off = new_hdr - old_gen_active_start;
            gc_card_table[off >> GC_CARD_SHIFT] = 1;

            payload_ptr = new_hdr + 8;
            val = ((intptr_t)payload_ptr) | HEAP_PTR_TAG;
            *slot_ptr = val;
        }

        if (type == TYPE_PAIR || type == TYPE_RATIONAL || type == TYPE_COMPLEX) {
            intptr_t* fields = (intptr_t*)payload_ptr;
            if (evacuate_jit_arena_value(&fields[0], arena_start, arena_end, depth + 1)) has_closure = 1;
            slot_ptr = &fields[1];
            continue;
        } else if (type == TYPE_VECTOR) {
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);
            uint64_t num_words = payload_size / 8;
            intptr_t* fields = (intptr_t*)payload_ptr;
            for (uint64_t i = 0; i < num_words; i++) {
                if (evacuate_jit_arena_value(&fields[i], arena_start, arena_end, depth + 1)) has_closure = 1;
            }
        }
        break;
    }
    return has_closure;
}

static uint64_t fnv1a_str_hash(const char* s) {
    uint64_t h = 1469598103934665603ULL;
    while (*s) {
        h ^= (uint8_t)(*s++);
        h *= 1099511628211ULL;
    }
    return h ? h : 1;
}

intptr_t scheme_jit_alloc_region(intptr_t text_total_val, intptr_t data_total_val) {
    size_t text_total = (size_t)(text_total_val >> 3);
    size_t data_total = (size_t)(data_total_val >> 3);
    uint8_t* region = (uint8_t*)mmap(
        NULL,
        text_total + data_total,
        PROT_READ | PROT_WRITE,
        MAP_PRIVATE | MAP_ANONYMOUS,
        -1,
        0);
    if (region == MAP_FAILED) {
        perror("JIT Error: mmap failed");
        exit(1);
    }
    return ((intptr_t)region) << 3;
}

intptr_t scheme_jit_resolve_symbol(intptr_t name_str) {
    const char* name = scheme_str_ptr(name_str);
    void* addr = resolve_external_symbol(name);
    return ((intptr_t)addr) << 3;
}

intptr_t scheme_jit_resolve_tls_tpoff(intptr_t name_str) {
    const char* name = scheme_str_ptr(name_str);
    intptr_t off = resolve_tls_tpoff(name);
    return off << 3;
}

intptr_t scheme_jit_run_linked_image(
    intptr_t text_full_bv,
    intptr_t rodata_full_bv,
    intptr_t data_full_bv,
    intptr_t meta_vec)
{
    intptr_t* vec_fields = (intptr_t*)UNTAG_HEAP_PTR(meta_vec);
    uint8_t* region = (uint8_t*)(vec_fields[0] >> 3);
    size_t text_total = (size_t)(vec_fields[1] >> 3);
    size_t rodata_total = (size_t)(vec_fields[2] >> 3);
    size_t data_total = (size_t)(vec_fields[3] >> 3);
    uintptr_t entry_addr = (uintptr_t)(vec_fields[4] >> 3);
    uintptr_t sm_addr = (uintptr_t)(vec_fields[5] >> 3);
    uintptr_t cm_addr = (uintptr_t)(vec_fields[6] >> 3);
    uintptr_t gr_addr = (uintptr_t)(vec_fields[7] >> 3);
    int has_sm = (int)(vec_fields[8] >> 3);

    uint8_t* text_base = region;
    uint8_t* rodata_base = region + text_total;
    uint8_t* data_base = rodata_base + rodata_total;

    size_t text_copy_len = GET_PAYLOAD_SIZE(GET_OBJECT_HEADER(text_full_bv));
    size_t rodata_copy_len = GET_PAYLOAD_SIZE(GET_OBJECT_HEADER(rodata_full_bv));
    size_t data_copy_len = GET_PAYLOAD_SIZE(GET_OBJECT_HEADER(data_full_bv));

    memcpy(text_base, (void*)UNTAG_HEAP_PTR(text_full_bv), text_copy_len);
    memcpy(rodata_base, (void*)UNTAG_HEAP_PTR(rodata_full_bv), rodata_copy_len);
    memcpy(data_base, (void*)UNTAG_HEAP_PTR(data_full_bv), data_copy_len);

    if (mprotect(text_base, text_total, PROT_READ | PROT_EXEC) != 0) {
        fprintf(stderr, "JIT Error: mprotect(PROT_READ | PROT_EXEC) failed\n");
        exit(1);
    }

    int dynamic_idx = -1;
    if (has_sm && sm_addr != 0) {
        uint64_t* maps = (uint64_t*)sm_addr;
        uint64_t dynamic_count = maps[0];
        if (dynamic_count > 1) {
            stackmap_entry_t* d_entries = (stackmap_entry_t*)&maps[1];
            for (uint64_t i = 1; i < dynamic_count; i++) {
                stackmap_entry_t key = d_entries[i];
                int64_t k = (int64_t)i - 1;
                while (k >= 0 && (uintptr_t)d_entries[k].label > (uintptr_t)key.label) {
                    d_entries[k + 1] = d_entries[k];
                    k--;
                }
                d_entries[k + 1] = key;
            }
        }
        int slot = acquire_dynamic_so_slot();
        if (slot < 0 || slot >= MAX_DYNAMIC_SO) {
            fprintf(stderr, "JIT Error: dynamic_so table exhausted (MAX_DYNAMIC_SO=%d)\n", MAX_DYNAMIC_SO);
            exit(1);
        }
        dynamic_idx = slot;
        __atomic_store_n(&dynamic_so_text_start[slot], (void*)text_base, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_text_end[slot], (void*)(text_base + text_total), __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_sorted[slot], 1, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_stackmaps[slot], maps, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_closure_maps[slot], cm_addr != 0 ? (uint64_t*)cm_addr : NULL, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_global_roots[slot], gr_addr != 0 ? (intptr_t**)gr_addr : NULL, __ATOMIC_RELEASE);
        __atomic_add_fetch(&dynamic_so_epoch, 1, __ATOMIC_SEQ_CST);
    }

    if (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST) || gc_pending) {
        scheme_enter_blocking_call();
        scheme_exit_blocking_call();
    }

    intptr_t (*entry)(void*, void*) = (intptr_t (*)(void*, void*))entry_addr;
    thread_t* self = current_thread_descriptor;
    void* prev_last_rbp = self ? self->last_scheme_rbp : NULL;
    void* prev_ret_addr = self ? self->blocking_c_call_return_address : NULL;
    intptr_t prev_entry_frame_size = self ? self->entry_frame_size : scheme_entry_frame_size;

    if (self && prev_last_rbp) {
        if (self->ffi_depth < 16) {
            int d = self->ffi_depth;
            self->ffi_saved_rbp[d] = prev_last_rbp;
            self->ffi_saved_ret_addr[d] = prev_ret_addr;
            self->ffi_saved_rbx[d] = self->saved_rbx;
            self->ffi_saved_r12[d] = self->saved_r12;
            self->ffi_saved_r13[d] = self->saved_r13;
            self->ffi_depth = d + 1;
        }
        self->last_scheme_rbp = NULL;
        self->blocking_c_call_return_address = NULL;
    }

    void* cur_nursery_free = (self && self->nursery_free) ? self->nursery_free : nursery_start;
    void* cur_nursery_end = (self && self->nursery_end_effective) ? self->nursery_end_effective : nursery_end_effective;
    void* old_bottom = scheme_stack_bottom;
    intptr_t result = safe_call_scheme_entry(entry, cur_nursery_free, cur_nursery_end);
    scheme_stack_bottom = old_bottom;
    if (self) {
        self->entry_frame_size = prev_entry_frame_size;
    } else {
        scheme_entry_frame_size = prev_entry_frame_size;
    }

    if (self && prev_last_rbp) {
        if (self->ffi_depth > 0) {
            self->ffi_depth--;
            int d = self->ffi_depth;
            self->last_scheme_rbp = self->ffi_saved_rbp[d];
            self->blocking_c_call_return_address = self->ffi_saved_ret_addr[d];
            self->saved_rbx = self->ffi_saved_rbx[d];
            self->saved_r12 = self->ffi_saved_r12[d];
            self->saved_r13 = self->ffi_saved_r13[d];
        } else {
            self->last_scheme_rbp = prev_last_rbp;
            self->blocking_c_call_return_address = prev_ret_addr;
        }
    }

    if (self && (self->nursery_free > self->nursery_start || remembered_set_count > 0)) {
        scheme_collect_garbage_local_with_roots(self, &result, 1);
    }

    active_syscall_buffer = &result;
    scheme_enter_blocking_call();
    scheme_rt_mutex_lock(&thread_table_mutex);

    size_t region_total = text_total + data_total;
    int has_closure = evacuate_jit_arena_value(&result, region, region + region_total, 0);
    if (!has_closure) {
        if (dynamic_idx >= 0) {
            __atomic_store_n(&dynamic_so_stackmaps[dynamic_idx], NULL, __ATOMIC_RELEASE);
            __atomic_store_n(&dynamic_so_closure_maps[dynamic_idx], NULL, __ATOMIC_RELEASE);
            __atomic_store_n(&dynamic_so_global_roots[dynamic_idx], NULL, __ATOMIC_RELEASE);
            __atomic_store_n(&dynamic_so_text_start[dynamic_idx], NULL, __ATOMIC_RELEASE);
            __atomic_store_n(&dynamic_so_text_end[dynamic_idx], NULL, __ATOMIC_RELEASE);
            __atomic_store_n(&dynamic_so_sorted[dynamic_idx], 0, __ATOMIC_RELEASE);
            release_dynamic_so_slot(dynamic_idx);
        }
        munmap(region, region_total);
    }

    scheme_rt_mutex_unlock(&thread_table_mutex);
    scheme_exit_blocking_call();
    active_syscall_buffer = NULL;

    return result;
}

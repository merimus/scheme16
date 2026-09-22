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

typedef struct {
    const char* name;
    uintptr_t addr;
    int sec_idx;
    int type;
    size_t size;
} jit_sym_entry_t;

static inline intptr_t pair_car(intptr_t p) {
    return ((intptr_t*)UNTAG_HEAP_PTR(p))[0];
}

static inline intptr_t pair_cdr(intptr_t p) {
    return ((intptr_t*)UNTAG_HEAP_PTR(p))[1];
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

typedef struct {
    jit_sym_entry_t* syms;
    size_t count;
    size_t* buckets;
    size_t mask;
} jit_sym_table_t;

static void init_jit_sym_table(jit_sym_table_t* tbl, jit_sym_entry_t* syms, size_t count) {
    tbl->syms = syms;
    tbl->count = count;
    size_t cap = 16;
    while (cap < count * 2 + 8) cap <<= 1;
    tbl->buckets = (size_t*)calloc(cap, sizeof(size_t));
    if (!tbl->buckets) {
        fprintf(stderr, "JIT Error: calloc failed for symbol table buckets\n");
        exit(1);
    }
    tbl->mask = cap - 1;
    for (size_t i = 0; i < count; i++) {
        uint64_t h = fnv1a_str_hash(syms[i].name);
        size_t pos = h & tbl->mask;
        while (tbl->buckets[pos] != 0) {
            pos = (pos + 1) & tbl->mask;
        }
        tbl->buckets[pos] = i + 1;
    }
}

static uintptr_t lookup_jit_sym(jit_sym_table_t* tbl, const char* name, int* found_out) {
    uint64_t h = fnv1a_str_hash(name);
    size_t pos = h & tbl->mask;
    while (tbl->buckets[pos] != 0) {
        size_t idx = tbl->buckets[pos] - 1;
        if (strcmp(tbl->syms[idx].name, name) == 0) {
            if (found_out) *found_out = 1;
            return tbl->syms[idx].addr;
        }
        pos = (pos + 1) & tbl->mask;
    }
    if (found_out) *found_out = 0;
    return 0;
}

static inline int32_t check_reloc_disp32(intptr_t disp, const char* sym_name, const char* reloc_kind) {
    if (disp < INT32_MIN || disp > INT32_MAX) {
        fprintf(stderr, "JIT Error: 32-bit %s relocation overflow for symbol '%s' (disp=%ld)\n",
                reloc_kind, sym_name, (long)disp);
        exit(1);
    }
    return (int32_t)disp;
}

intptr_t scheme_jit_execute_module(
    intptr_t text_bv,
    intptr_t rodata_bv,
    intptr_t data_bv,
    intptr_t sym_list,
    intptr_t reloc_list)
{
    uint64_t text_hdr = GET_OBJECT_HEADER(text_bv);
    size_t text_len = GET_PAYLOAD_SIZE(text_hdr);
    uint8_t* text_src = (uint8_t*)UNTAG_HEAP_PTR(text_bv);

    uint64_t rodata_hdr = GET_OBJECT_HEADER(rodata_bv);
    size_t rodata_len = GET_PAYLOAD_SIZE(rodata_hdr);
    uint8_t* rodata_src = (uint8_t*)UNTAG_HEAP_PTR(rodata_bv);

    uint64_t data_hdr = GET_OBJECT_HEADER(data_bv);
    size_t data_len = GET_PAYLOAD_SIZE(data_hdr);
    uint8_t* data_src = (uint8_t*)UNTAG_HEAP_PTR(data_bv);

    // Count symbols and relocations
    size_t num_syms = 0;
    for (intptr_t cur = sym_list; cur != SCHEME_NIL_VAL; cur = pair_cdr(cur)) {
        num_syms++;
    }
    size_t num_relocs = 0;
    for (intptr_t cur = reloc_list; cur != SCHEME_NIL_VAL; cur = pair_cdr(cur)) {
        num_relocs++;
    }

    size_t page_size = 4096;
    size_t plt_max_size = (num_relocs + 1) * 8;
    size_t got_max_size = (num_relocs + 1) * 8;

    size_t text_total = ((text_len + plt_max_size + page_size - 1) / page_size) * page_size;
    size_t rodata_aligned = (rodata_len + 7) & ~7ULL;
    size_t got_offset_in_rodata = rodata_aligned;
    size_t rodata_total = (rodata_aligned + got_max_size + 7) & ~7ULL;
    size_t data_aligned = (data_len + 7) & ~7ULL;
    size_t data_total = ((rodata_total + data_aligned + page_size - 1) / page_size) * page_size;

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

    uint8_t* text_base = region;
    uint8_t* rodata_base = region + text_total;
    uint8_t* data_base = rodata_base + rodata_total;

    memcpy(text_base, text_src, text_len);
    memcpy(rodata_base, rodata_src, rodata_len);
    memcpy(data_base, data_src, data_len);

    size_t next_plt_off = (text_len + 7) & ~7ULL;
    size_t next_got_off = got_offset_in_rodata;

    // Populate symbol table
    jit_sym_entry_t* syms = (jit_sym_entry_t*)calloc(num_syms + 1, sizeof(jit_sym_entry_t));
    if (!syms) {
        fprintf(stderr, "JIT Error: calloc failed for symbol table\n");
        exit(1);
    }
    size_t idx = 0;
    for (intptr_t cur = sym_list; cur != SCHEME_NIL_VAL && idx < num_syms; cur = pair_cdr(cur)) {
        intptr_t entry = pair_car(cur);
        const char* name = scheme_str_ptr(pair_car(entry));
        intptr_t r1 = pair_cdr(entry);
        int sec_idx = (int)(pair_car(r1) >> 3);
        intptr_t r2 = pair_cdr(r1);
        size_t offset = (size_t)(pair_car(r2) >> 3);
        intptr_t r3 = pair_cdr(r2);
        intptr_t r4 = (r3 != SCHEME_NIL_VAL) ? pair_cdr(r3) : SCHEME_NIL_VAL;
        int type = (r4 != SCHEME_NIL_VAL) ? (int)(pair_car(r4) >> 3) : 0;
        intptr_t r5 = (r4 != SCHEME_NIL_VAL) ? pair_cdr(r4) : SCHEME_NIL_VAL;
        size_t sz = (r5 != SCHEME_NIL_VAL) ? (size_t)(pair_car(r5) >> 3) : 0;

        uintptr_t base = (sec_idx == 1) ? (uintptr_t)text_base
                       : (sec_idx == 2) ? (uintptr_t)rodata_base
                                        : (uintptr_t)data_base;
        syms[idx].name = name;
        syms[idx].addr = base + offset;
        syms[idx].sec_idx = sec_idx;
        syms[idx].type = type;
        syms[idx].size = sz;
        idx++;
    }
    jit_sym_table_t sym_tbl;
    init_jit_sym_table(&sym_tbl, syms, idx);

    // Apply relocations
    for (intptr_t cur = reloc_list; cur != SCHEME_NIL_VAL; cur = pair_cdr(cur)) {
        intptr_t entry = pair_car(cur);
        int sec_idx = (int)(pair_car(entry) >> 3);
        intptr_t r1 = pair_cdr(entry);
        size_t offset = (size_t)(pair_car(r1) >> 3);
        intptr_t r2 = pair_cdr(r1);
        const char* sym_name = scheme_str_ptr(pair_car(r2));
        intptr_t r3 = pair_cdr(r2);
        int type_code = (int)(pair_car(r3) >> 3);
        intptr_t r4 = pair_cdr(r3);
        intptr_t addend = (pair_car(r4) >> 3);

        uint8_t* patch_ptr = (sec_idx == 1) ? (text_base + offset)
                           : (sec_idx == 2) ? (rodata_base + offset)
                                            : (data_base + offset);

        int is_local = 0;
        uintptr_t local_addr = lookup_jit_sym(&sym_tbl, sym_name, &is_local);

        if (type_code == 1) {
            // R_X86_64_64: 64-bit absolute
            uintptr_t target = is_local ? local_addr : (uintptr_t)resolve_external_symbol(sym_name);
            *(uint64_t*)patch_ptr = (uint64_t)(target + addend);
        } else if (type_code == 2) {
            // R_X86_64_PC32: 32-bit PC-relative
            uintptr_t target = is_local ? local_addr : (uintptr_t)resolve_external_symbol(sym_name);
            intptr_t disp = (intptr_t)(target + addend) - (intptr_t)patch_ptr;
            *(int32_t*)patch_ptr = check_reloc_disp32(disp, sym_name, "R_X86_64_PC32");
        } else if (type_code == 4) {
            // R_X86_64_PLT32: Procedure call
            if (is_local) {
                intptr_t disp = (intptr_t)(local_addr + addend) - (intptr_t)patch_ptr;
                *(int32_t*)patch_ptr = check_reloc_disp32(disp, sym_name, "R_X86_64_PLT32");
            } else {
                uint64_t* got_slot = (uint64_t*)(rodata_base + next_got_off);
                next_got_off += 8;
                *got_slot = (uint64_t)resolve_external_symbol(sym_name);

                uint8_t* plt_stub = text_base + next_plt_off;
                next_plt_off += 8;
                plt_stub[0] = 0xff;
                plt_stub[1] = 0x25; // jmpq *disp32(%rip)
                int32_t got_disp = check_reloc_disp32((intptr_t)got_slot - (intptr_t)(plt_stub + 6), sym_name, "PLT-GOT");
                *(int32_t*)(plt_stub + 2) = got_disp;
                plt_stub[6] = 0x90;
                plt_stub[7] = 0x90;

                intptr_t call_disp = (intptr_t)((uintptr_t)plt_stub + addend) - (intptr_t)patch_ptr;
                *(int32_t*)patch_ptr = check_reloc_disp32(call_disp, sym_name, "R_X86_64_PLT32");
            }
        } else if (type_code == 9) {
            // R_X86_64_GOTPCREL: 32-bit PC-relative to GOT slot
            uint64_t* got_slot = (uint64_t*)(rodata_base + next_got_off);
            next_got_off += 8;
            *got_slot = is_local ? (uint64_t)local_addr : (uint64_t)resolve_external_symbol(sym_name);
            intptr_t disp = (intptr_t)((uintptr_t)got_slot + addend) - (intptr_t)patch_ptr;
            *(int32_t*)patch_ptr = check_reloc_disp32(disp, sym_name, "R_X86_64_GOTPCREL");
        } else if (type_code == 22) {
            // R_X86_64_GOTTPOFF: 32-bit PC-relative to GOT slot holding TLS offset
            int64_t* got_slot = (int64_t*)(rodata_base + next_got_off);
            next_got_off += 8;
            *got_slot = (int64_t)resolve_tls_tpoff(sym_name);
            intptr_t disp = (intptr_t)((uintptr_t)got_slot + addend) - (intptr_t)patch_ptr;
            *(int32_t*)patch_ptr = check_reloc_disp32(disp, sym_name, "R_X86_64_GOTTPOFF");
        } else {
            fprintf(stderr, "JIT Error: Unsupported relocation type %d for '%s'\n", type_code, sym_name);
            exit(1);
        }
    }

    // Make .text executable
    if (mprotect(text_base, text_total, PROT_READ | PROT_EXEC) != 0) {
        fprintf(stderr, "JIT Error: mprotect(PROT_READ | PROT_EXEC) failed\n");
        exit(1);
    }

    // Write perf map if SCHEME16_PERF_MAP is enabled
    const char* perf_env = getenv("SCHEME16_PERF_MAP");
    if (perf_env && strcmp(perf_env, "1") == 0) {
        char path[128];
        snprintf(path, sizeof(path), "/tmp/perf-%d.map", getpid());
        FILE* fp = fopen(path, "a");
        if (fp) {
            for (size_t i = 0; i < num_syms; i++) {
                if (syms[i].type == 2 && syms[i].size > 0) {
                    fprintf(fp, "%lx %lx %s\n",
                            (unsigned long)syms[i].addr,
                            (unsigned long)syms[i].size,
                            syms[i].name);
                }
            }
            fclose(fp);
        }
    }

    // Register dynamic stackmaps, closure maps, and global roots for GC
    int has_sm = 0, has_cm = 0, has_gr = 0;
    uintptr_t sm_addr = lookup_jit_sym(&sym_tbl, "scheme_stackmaps", &has_sm);
    uintptr_t cm_addr = lookup_jit_sym(&sym_tbl, "scheme_closure_maps", &has_cm);
    uintptr_t gr_addr = lookup_jit_sym(&sym_tbl, "scheme_global_roots", &has_gr);

    int dynamic_idx = -1;
    if (has_sm) {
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
        __atomic_store_n(&dynamic_so_closure_maps[slot], has_cm ? (uint64_t*)cm_addr : NULL, __ATOMIC_RELEASE);
        __atomic_store_n(&dynamic_so_global_roots[slot], has_gr ? (intptr_t**)gr_addr : NULL, __ATOMIC_RELEASE);
        __atomic_add_fetch(&dynamic_so_epoch, 1, __ATOMIC_SEQ_CST);
    }

    int has_entry = 0;
    uintptr_t entry_addr = lookup_jit_sym(&sym_tbl, "scheme_entry", &has_entry);
    if (!has_entry) {
        fprintf(stderr, "JIT Error: 'scheme_entry' symbol not found in JIT module\n");
        exit(1);
    }

    free(sym_tbl.buckets);
    free(syms);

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

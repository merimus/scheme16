#include "runtime.h"
#include "gc.h"
#include "primitives.h"
#include "bignum.h"
#include <errno.h>

#define MAX_DYNAMIC_SYMBOLS 8388608
#define DYN_SYM_CHUNK_BITS 12
#define DYN_SYM_CHUNK_SIZE (1 << DYN_SYM_CHUNK_BITS)
#define DYN_SYM_MAX_CHUNKS (MAX_DYNAMIC_SYMBOLS >> DYN_SYM_CHUNK_BITS)

scheme_rt_mutex_t symbol_table_mutex = SCHEME_RT_MUTEX_INITIALIZER;
static char** dynamic_symbol_chunks[DYN_SYM_MAX_CHUNKS];
int dynamic_symbols_count = 0;

symbol_entry_t* symbol_hash_table[HASH_TABLE_SIZE];
static int hash_table_initialized = 0;
int static_symbol_count = 0;

static uint32_t djb2_hash(const char* str) {
    uint32_t hash = 5381;
    int c;
    while ((c = *str++)) {
        hash = ((hash << 5) + hash) + c;
    }
    return hash;
}

static void initialize_symbol_hash_table(void) REQUIRES(symbol_table_mutex) {
    extern const char* symbol_names[];
    int count = 0;
    for (int i = 0; symbol_names[i] != NULL; i++) {
        uint32_t raw_hash = djb2_hash(symbol_names[i]);
        uint32_t h = raw_hash & (HASH_TABLE_SIZE - 1);
        symbol_entry_t* entry = malloc(sizeof(symbol_entry_t));
        if (!entry) {
            fprintf(stderr, "Fatal: Out of memory in initialize_symbol_hash_table!\n");
            exit(1);
        }
        entry->name = symbol_names[i];
        entry->hash = raw_hash;
        entry->symbol_val = (intptr_t)((i << 8) | 0x1F);
        entry->next = symbol_hash_table[h];
        __atomic_store_n(&symbol_hash_table[h], entry, __ATOMIC_RELEASE);
        count++;
    }
    __atomic_store_n(&static_symbol_count, count, __ATOMIC_RELEASE);
    __atomic_store_n(&hash_table_initialized, 1, __ATOMIC_RELEASE);
}

void scheme_arity_error(intptr_t expected, intptr_t got) {
    fprintf(stderr, "Runtime Error: Arity mismatch. Expected at least %ld, got %ld.\n", expected, got);
    exit(1);
}

intptr_t get_symbol(const char* name) {
    uint32_t raw_hash = djb2_hash(name);
    uint32_t h = raw_hash & (HASH_TABLE_SIZE - 1);

    // Lock-free fast path for already-interned static and dynamic symbols
    if (__builtin_expect(__atomic_load_n(&hash_table_initialized, __ATOMIC_ACQUIRE), 1)) {
        symbol_entry_t* curr = __atomic_load_n(&symbol_hash_table[h], __ATOMIC_ACQUIRE);
        while (curr != NULL) {
            if (curr->hash == raw_hash && curr->name[0] == name[0] && strcmp(curr->name, name) == 0) {
                return curr->symbol_val;
            }
            curr = curr->next;
        }
    }

    scheme_rt_mutex_lock(&symbol_table_mutex);
    if (!__atomic_load_n(&hash_table_initialized, __ATOMIC_RELAXED)) {
        initialize_symbol_hash_table();
    }

    symbol_entry_t* curr = __atomic_load_n(&symbol_hash_table[h], __ATOMIC_RELAXED);
    while (curr != NULL) {
        if (curr->hash == raw_hash && curr->name[0] == name[0] && strcmp(curr->name, name) == 0) {
            scheme_rt_mutex_unlock(&symbol_table_mutex);
            return curr->symbol_val;
        }
        curr = curr->next;
    }

    int cur_dyn_count = __atomic_load_n(&dynamic_symbols_count, __ATOMIC_RELAXED);
    if (cur_dyn_count >= MAX_DYNAMIC_SYMBOLS) {
        scheme_rt_mutex_unlock(&symbol_table_mutex);
        fprintf(stderr, "Fatal: Dynamic symbol table overflow!\n");
        exit(1);
    }
    char* name_copy = strdup(name);
    if (!name_copy) {
        scheme_rt_mutex_unlock(&symbol_table_mutex);
        fprintf(stderr, "Fatal: Out of memory in strdup in get_symbol!\n");
        exit(1);
    }

    int chunk_idx = cur_dyn_count >> DYN_SYM_CHUNK_BITS;
    int chunk_off = cur_dyn_count & (DYN_SYM_CHUNK_SIZE - 1);
    char** chunk = __atomic_load_n(&dynamic_symbol_chunks[chunk_idx], __ATOMIC_RELAXED);
    if (!chunk) {
        chunk = (char**)calloc(DYN_SYM_CHUNK_SIZE, sizeof(char*));
        if (!chunk) {
            scheme_rt_mutex_unlock(&symbol_table_mutex);
            fprintf(stderr, "Fatal: Out of memory allocating dynamic symbol chunk!\n");
            exit(1);
        }
        __atomic_store_n(&dynamic_symbol_chunks[chunk_idx], chunk, __ATOMIC_RELEASE);
    }
    chunk[chunk_off] = name_copy;

    int stat_count = __atomic_load_n(&static_symbol_count, __ATOMIC_RELAXED);
    intptr_t val = (intptr_t)(((stat_count + cur_dyn_count) << 8) | 0x1F);
    __atomic_store_n(&dynamic_symbols_count, cur_dyn_count + 1, __ATOMIC_RELEASE);

    symbol_entry_t* entry = malloc(sizeof(symbol_entry_t));
    if (!entry) {
        scheme_rt_mutex_unlock(&symbol_table_mutex);
        fprintf(stderr, "Fatal: Out of memory in malloc in get_symbol!\n");
        exit(1);
    }
    entry->name = name_copy;
    entry->hash = raw_hash;
    entry->symbol_val = val;
    entry->next = __atomic_load_n(&symbol_hash_table[h], __ATOMIC_RELAXED);
    __atomic_store_n(&symbol_hash_table[h], entry, __ATOMIC_RELEASE);

    scheme_rt_mutex_unlock(&symbol_table_mutex);
    return val;
}

static inline void add_to_remembered_set(intptr_t* slot) {
    gc_mark_card(slot);
}

intptr_t allocate_pair(intptr_t car, intptr_t cdr) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        intptr_t roots[2] = { car, cdr };
        intptr_t* prev_roots; int prev_count;
        gc_push_extra_roots(roots, 2, &prev_roots, &prev_count);
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_PAIR, 16, 0);
        gc_pop_extra_roots(prev_roots, prev_count);
        car = roots[0];
        cdr = roots[1];
        intptr_t* payload = (intptr_t*)UNTAG_HEAP_PTR(oldgen_obj);
        payload[0] = car;
        payload[1] = cdr;
        if (is_heap_ptr(car) && is_in_current_nursery(UNTAG_HEAP_PTR(car))) {
            add_to_remembered_set(&payload[0]);
        }
        if (is_heap_ptr(cdr) && is_in_current_nursery(UNTAG_HEAP_PTR(cdr))) {
            add_to_remembered_set(&payload[1]);
        }
        return oldgen_obj;
    }
    *(uint64_t*)free_ptr = MAKE_HEADER(16, TYPE_PAIR, 0);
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
    
    if (free_ptr + total_bytes > r14) {
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, len, 0);
        char* dest = (char*)UNTAG_HEAP_PTR(oldgen_obj);
        memcpy(dest, str, len);
        dest[len] = '\0';
        return oldgen_obj;
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(len, TYPE_STRING, 0);
    
    memset(free_ptr + 8, 0, aligned_len);
    strcpy((char*)(free_ptr + 8), str);
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t scheme_string_append(intptr_t str1_val, intptr_t str2_val) {
    intptr_t roots[2] = { str1_val, str2_val };
    intptr_t* prev_roots; int prev_count;
    gc_push_extra_roots(roots, 2, &prev_roots, &prev_count);
    intptr_t res = scheme_string_append_safepoint(&roots[0], &roots[1]);
    gc_pop_extra_roots(prev_roots, prev_count);
    return res;
}

intptr_t scheme_string_append_safepoint(intptr_t* str1_slot, intptr_t* str2_slot) {
    intptr_t str1_val = *str1_slot;
    intptr_t str2_val = *str2_slot;
    if ((str1_val & HEAP_PTR_MASK) != HEAP_PTR_TAG || (str2_val & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
        fprintf(stderr, "Fatal: scheme_string_append expects string heap pointers\n");
        exit(1);
    }
    uint64_t header1 = GET_OBJECT_HEADER(str1_val);
    uint64_t header2 = GET_OBJECT_HEADER(str2_val);
    int len1 = GET_PAYLOAD_SIZE(header1);
    int len2 = GET_PAYLOAD_SIZE(header2);
    
    int total_len = len1 + len2;
    int aligned_len = ((total_len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    uint8_t* free_ptr = r15;
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_bytes > r14) {
            intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, total_len, 0);
            uint8_t* dest = (uint8_t*)UNTAG_HEAP_PTR(oldgen_obj);
            memcpy(dest, (const void*)UNTAG_HEAP_PTR(*str1_slot), len1);
            memcpy(dest + len1, (const void*)UNTAG_HEAP_PTR(*str2_slot), len2);
            dest[total_len] = '\0';
            return oldgen_obj;
        }
    }

    *(uint64_t*)free_ptr = MAKE_HEADER(total_len, TYPE_STRING, 0);
    uint8_t* dest = free_ptr + 8;
    memset(dest, 0, aligned_len);
    
    memcpy(dest, (const void*)UNTAG_HEAP_PTR(*str1_slot), len1);
    memcpy(dest + len1, (const void*)UNTAG_HEAP_PTR(*str2_slot), len2);
    dest[total_len] = '\0';
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)dest | HEAP_PTR_TAG;
}

intptr_t scheme_string_append_multi(intptr_t list_val) {
    if (list_val == SCHEME_NIL_VAL) {
        return allocate_string("");
    }
    
    // First pass: compute total length
    uint64_t total_len = 0;
    intptr_t curr = list_val;
    while (curr != SCHEME_NIL_VAL) {
        if ((curr & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
            fprintf(stderr, "Fatal: scheme_string_append_multi expects list of strings\n");
            exit(1);
        }
        intptr_t* pair = (intptr_t*)UNTAG_HEAP_PTR(curr);
        intptr_t str_val = pair[0];
        if ((str_val & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
            fprintf(stderr, "Fatal: scheme_string_append_multi element is not a string\n");
            exit(1);
        }
        uint64_t header = GET_OBJECT_HEADER(str_val);
        total_len += GET_PAYLOAD_SIZE(header);
        curr = pair[1];
    }
    
    int aligned_len = ((total_len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    uint64_t nursery_size = nursery_end - nursery_start;
    uint8_t* free_ptr = r15;
    if (total_bytes > (nursery_size / 2) || free_ptr + total_bytes > r14) {
        intptr_t* prev_roots; int prev_count;
        gc_push_extra_roots(&list_val, 1, &prev_roots, &prev_count);
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, total_len, 0);
        gc_pop_extra_roots(prev_roots, prev_count);
        uint8_t* dest = (uint8_t*)UNTAG_HEAP_PTR(oldgen_obj);
        curr = list_val;
        uint64_t offset = 0;
        while (curr != SCHEME_NIL_VAL) {
            intptr_t* pair = (intptr_t*)UNTAG_HEAP_PTR(curr);
            intptr_t str_val = pair[0];
            uint64_t header = GET_OBJECT_HEADER(str_val);
            uint64_t s_len = GET_PAYLOAD_SIZE(header);
            memcpy(dest + offset, (const void*)UNTAG_HEAP_PTR(str_val), s_len);
            offset += s_len;
            curr = pair[1];
        }
        dest[total_len] = '\0';
        return oldgen_obj;
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(total_len, TYPE_STRING, 0);
    uint8_t* dest = free_ptr + 8;
    memset(dest, 0, aligned_len);
    
    curr = list_val;
    uint64_t offset = 0;
    while (curr != SCHEME_NIL_VAL) {
        intptr_t* pair = (intptr_t*)UNTAG_HEAP_PTR(curr);
        intptr_t str_val = pair[0];
        uint64_t header = GET_OBJECT_HEADER(str_val);
        uint64_t s_len = GET_PAYLOAD_SIZE(header);
        memcpy(dest + offset, (const void*)UNTAG_HEAP_PTR(str_val), s_len);
        offset += s_len;
        curr = pair[1];
    }
    dest[total_len] = '\0';
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)dest | HEAP_PTR_TAG;
}

intptr_t scheme_bytevector_copy_bytes(intptr_t to_val, intptr_t at_val, intptr_t from_val, intptr_t start_val, intptr_t end_val) {
    if ((to_val & HEAP_PTR_MASK) != HEAP_PTR_TAG || (from_val & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
        fprintf(stderr, "Fatal: bytevector-copy! expects heap pointers\n");
        exit(1);
    }
    uint8_t* to_payload = (uint8_t*)(to_val - 1);
    uint8_t* from_payload = (uint8_t*)(from_val - 1);
    intptr_t at = at_val >> 3;
    intptr_t start = start_val >> 3;
    intptr_t end = end_val >> 3;
    intptr_t count = end - start;
    if (count > 0) {
        memmove(to_payload + at, from_payload + start, count);
    }
    return SCHEME_VOID_VAL;
}

intptr_t scheme_code_to_string(intptr_t code_val) {
    long code = code_val >> 3;
    uint8_t* free_ptr = r15;
    int len = 1;
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    if (free_ptr + total_bytes > r14) {
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, len, 0);
        char* dest = (char*)(oldgen_obj - 1);
        dest[0] = (char)code;
        dest[1] = '\0';
        return oldgen_obj;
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
    intptr_t start = start_val >> 3;
    intptr_t end = end_val >> 3;
    int len = end - start;
    if (len < 0) len = 0;
    
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    uint64_t nursery_size = nursery_end - nursery_start;
    if (total_bytes > (nursery_size / 2) || free_ptr + total_bytes > r14) {
        intptr_t* prev_roots; int prev_count;
        gc_push_extra_roots(&bv_val, 1, &prev_roots, &prev_count);
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, len, 0);
        gc_pop_extra_roots(prev_roots, prev_count);
        uint8_t* dest = (uint8_t*)(oldgen_obj - 1);
        const uint8_t* bv = (const uint8_t*)(bv_val - 1);
        memcpy(dest, bv + start, len);
        dest[len] = '\0';
        return oldgen_obj;
    }
    
    const uint8_t* bv = (const uint8_t*)(bv_val - 1);
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)len << HEAP_TYPE_SHIFT) | TYPE_STRING);
    memset(free_ptr + 8, 0, aligned_len);
    memcpy(free_ptr + 8, bv + start, len);
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_bytevector_slice_to_string_safepoint(intptr_t* bv_slot, intptr_t start_val, intptr_t end_val) {
    intptr_t bv_val = *bv_slot;
    if ((bv_val & 7) != HEAP_PTR_TAG) {
        fprintf(stderr, "Fatal: scheme_bytevector_slice_to_string expects heap pointer\n");
        exit(1);
    }
    intptr_t start = start_val >> 3;
    intptr_t end = end_val >> 3;
    int len = end - start;
    if (len < 0) len = 0;
    
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    uint8_t* free_ptr = r15;
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_bytes > r14) {
            intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, len, 0);
            uint8_t* dest = (uint8_t*)(oldgen_obj - 1);
            memcpy(dest, (uint8_t*)(*bv_slot - 1) + start, len);
            dest[len] = '\0';
            return oldgen_obj;
        }
    }
    
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)len << HEAP_TYPE_SHIFT) | TYPE_STRING);
    memset(free_ptr + 8, 0, aligned_len);
    memcpy(free_ptr + 8, (uint8_t*)(*bv_slot - 1) + start, len);
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_make_vector(intptr_t size, intptr_t init_val, uint64_t asid) {
    uint8_t* free_ptr = r15;
    intptr_t element_count = size >> 3;
    intptr_t payload_bytes = element_count * 8;
    intptr_t total_bytes = 8 + payload_bytes;
    
    if (free_ptr + total_bytes > r14) {
        intptr_t roots[1] = { init_val };
        intptr_t* prev_roots; int prev_count;
        gc_push_extra_roots(roots, 1, &prev_roots, &prev_count);
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_VECTOR, payload_bytes, asid);
        gc_pop_extra_roots(prev_roots, prev_count);
        init_val = roots[0];
        intptr_t* payload = (intptr_t*)(oldgen_obj - 1);
        for (intptr_t i = 0; i < element_count; i++) {
            payload[i] = init_val;
        }
        if (is_heap_ptr(init_val) && is_in_current_nursery((void*)(init_val - HEAP_PTR_TAG))) {
            for (intptr_t i = 0; i < element_count; i++) {
                add_to_remembered_set(&payload[i]);
            }
        }
        return oldgen_obj;
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(payload_bytes, TYPE_VECTOR, asid);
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
    long alloc_bytes = get_object_alloc_size(type, payload_bytes);
    long total_bytes = alloc_bytes + 8;

    uint8_t* free_ptr = immix_allocate_old_gen_mutator((uint64_t)total_bytes);

    *(uint64_t*)free_ptr = MAKE_HEADER(payload_bytes, type, asid);

    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    if (type == TYPE_BYTEVECTOR || type == TYPE_STRING) {
        memset(payload, 0, (size_t)alloc_bytes);
    } else {
        long words = alloc_bytes / 8;
        for (long i = 0; i < words; i++) {
            payload[i] = SCHEME_FALSE_VAL;
        }
    }

    return (intptr_t)(free_ptr + 8) | HEAP_PTR_TAG;
}

intptr_t scheme_make_bytevector(intptr_t size, intptr_t init_val, uint64_t asid) {
    uint8_t* free_ptr = r15;
    intptr_t byte_count = UNTAG_FIXNUM(size);
    intptr_t aligned_bytes = (byte_count + 7) & ~7;
    intptr_t total_bytes = 8 + aligned_bytes;
    
    if (free_ptr + total_bytes > r14) {
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_BYTEVECTOR, byte_count, asid);
        uint8_t* payload = (uint8_t*)UNTAG_HEAP_PTR(oldgen_obj);
        uint8_t raw_byte = (uint8_t)UNTAG_FIXNUM(init_val);
        memset(payload, raw_byte, aligned_bytes);
        return oldgen_obj;
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(byte_count, TYPE_BYTEVECTOR, asid);
    uint8_t* payload = free_ptr + 8;
    uint8_t raw_byte = (uint8_t)UNTAG_FIXNUM(init_val);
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
    *(uint64_t*)free_ptr = MAKE_HEADER(sizeof(double), TYPE_FLONUM, asid);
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
    return (jiffies << 3);
}

intptr_t scheme_quotient(intptr_t x, intptr_t y) {
    if (((x | y) & 7) != 0 || (x == (intptr_t)0x8000000000000000ULL && y == -8)) {
        return bignum_quotient(x, y);
    }
    long a = x >> 3;
    long b = y >> 3;
    if (b == 0) {
        fprintf(stderr, "Error: division by zero in quotient\n");
        exit(1);
    }
    return (intptr_t)((a / b) << 3);
}

intptr_t scheme_remainder(intptr_t x, intptr_t y) {
    if (((x | y) & 7) != 0) {
        return bignum_remainder(x, y);
    }
    long a = x >> 3;
    long b = y >> 3;
    if (b == 0) {
        fprintf(stderr, "Error: division by zero in remainder\n");
        exit(1);
    }
    return (intptr_t)((a % b) << 3);
}

intptr_t scheme_modulo(intptr_t x, intptr_t y) {
    if (((x | y) & 7) != 0) {
        return bignum_modulo(x, y);
    }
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
            return (val < 0) ? SCHEME_FIXNUM_VAL(-1) : 0;
        }
        return (intptr_t)((val >> rshift) << 3);
    }
}

static inline intptr_t apply_unary_flonum_op(intptr_t x, double (*op)(double), const char* name) {
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(x);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
            double val = *(double*)UNTAG_HEAP_PTR(x);
            return allocate_flonum(op(val), 0);
        }
    }
    fprintf(stderr, "Error: %s expects flonum\n", name);
    exit(1);
}

#define DEFINE_UNARY_FLONUM_PRIM(name) \
    intptr_t scheme_##name(intptr_t x) { \
        return apply_unary_flonum_op(x, name, #name); \
    }

DEFINE_UNARY_FLONUM_PRIM(sin)
DEFINE_UNARY_FLONUM_PRIM(cos)
DEFINE_UNARY_FLONUM_PRIM(tan)
DEFINE_UNARY_FLONUM_PRIM(asin)
DEFINE_UNARY_FLONUM_PRIM(acos)
DEFINE_UNARY_FLONUM_PRIM(atan)

intptr_t scheme_atan2(intptr_t y, intptr_t x) {
    double dy = 0.0;
    double dx = 0.0;
    if ((y & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(y);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) dy = *(double*)UNTAG_HEAP_PTR(y);
    } else if ((y & FIXNUM_MASK) == FIXNUM_TAG) {
        dy = (double)UNTAG_FIXNUM(y);
    }
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(x);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) dx = *(double*)UNTAG_HEAP_PTR(x);
    } else if ((x & FIXNUM_MASK) == FIXNUM_TAG) {
        dx = (double)UNTAG_FIXNUM(x);
    }
    return allocate_flonum(atan2(dy, dx), 0);
}

DEFINE_UNARY_FLONUM_PRIM(log)
DEFINE_UNARY_FLONUM_PRIM(exp)
DEFINE_UNARY_FLONUM_PRIM(sqrt)

intptr_t scheme_nan_p(intptr_t x) {
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(x);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
            double val = *(double*)UNTAG_HEAP_PTR(x);
            return SCHEME_BOOL_VAL(isnan(val));
        }
    }
    return SCHEME_FALSE_VAL;
}

intptr_t scheme_infinite_p(intptr_t x) {
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(x);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
            double val = *(double*)UNTAG_HEAP_PTR(x);
            return SCHEME_BOOL_VAL(isinf(val));
        }
    }
    return SCHEME_FALSE_VAL;
}

intptr_t scheme_finite_p(intptr_t x) {
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(x);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
            double val = *(double*)UNTAG_HEAP_PTR(x);
            return SCHEME_BOOL_VAL(isfinite(val));
        }
    }
    return SCHEME_TRUE_VAL; // Exact integers are finite
}

intptr_t scheme_flonum_p(intptr_t x) {
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG && (uintptr_t)x > 0x1000) {
        uint64_t header = GET_OBJECT_HEADER(x);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
            return SCHEME_TRUE_VAL;
        }
    }
    return SCHEME_FALSE_VAL;
}

intptr_t scheme_integer_to_flonum(intptr_t x) {
    if ((x & 7) == 0) {
        long val = x >> 3;
        return allocate_flonum((double)val, 0);
    }
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - HEAP_PTR_TAG) - 8);
        uint8_t type = (header & HEAP_TYPE_MASK);
        if (type == TYPE_FLONUM) {
            return x;
        }
        if (type == TYPE_BIGNUM) {
            int64_t sign = bignum_sign(x);
            uint32_t count = bignum_limb_count(x);
            uint32_t* limbs = bignum_limbs(x);
            double res = 0.0;
            for (int i = (int)count - 1; i >= 0; i--) {
                res = res * 4294967296.0 + (double)limbs[i];
            }
            return allocate_flonum((sign < 0) ? -res : res, 0);
        }
    }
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

intptr_t scheme_command_line(void) {
    intptr_t head = SCHEME_NIL_VAL;
    intptr_t* prev_roots;
    int prev_count;
    gc_push_extra_roots(&head, 1, &prev_roots, &prev_count);
    for (int i = global_argc - 1; i >= 0; i--) {
        intptr_t str_val = allocate_string(global_argv[i]);
        head = allocate_pair(str_val, head);
    }
    gc_pop_extra_roots(prev_roots, prev_count);
    return head;
}

intptr_t scheme_get_environment_variable(intptr_t key_string_ptr) {
    char* key = (char*)(key_string_ptr & ~7);
    char* val = getenv(key);
    if (val == NULL) {
        return SCHEME_FALSE_VAL;
    }
    return allocate_string(val);
}

intptr_t scheme_file_exists(intptr_t filename_ptr) {
    char* filename = (char*)(filename_ptr & ~7);
    if (access(filename, F_OK) == 0) {
        return SCHEME_TRUE_VAL;
    }
    return SCHEME_FALSE_VAL;
}

intptr_t scheme_delete_file(intptr_t filename_ptr) {
    char* filename = (char*)(filename_ptr & ~7);
    if (unlink(filename) == 0) {
        return SCHEME_TRUE_VAL;
    }
    return SCHEME_FALSE_VAL;
}

static __thread char gensym_prefix[64] = "g";

void scheme_set_gensym_namespace(const char* prefix) {
    if (prefix && prefix[0] != '\0') {
        snprintf(gensym_prefix, sizeof(gensym_prefix), "g16_%s_", prefix);
    } else {
        strcpy(gensym_prefix, "g");
    }
}

intptr_t scheme_gensym(void) {
    static int gensym_counter = 0;
    int id = __atomic_fetch_add(&gensym_counter, 1, __ATOMIC_RELAXED);
    char buf[128];
    const char* pfx = (gensym_prefix[0] != '\0') ? gensym_prefix : "g";
    snprintf(buf, sizeof(buf), "%s%d", pfx, id);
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
        int cur_dyn_count = __atomic_load_n(&dynamic_symbols_count, __ATOMIC_ACQUIRE);
        if (dyn_idx < (uintptr_t)cur_dyn_count) {
            uintptr_t chunk_idx = dyn_idx >> DYN_SYM_CHUNK_BITS;
            uintptr_t chunk_off = dyn_idx & (DYN_SYM_CHUNK_SIZE - 1);
            char** chunk = __atomic_load_n(&dynamic_symbol_chunks[chunk_idx], __ATOMIC_ACQUIRE);
            if (chunk && chunk[chunk_off] != NULL) {
                return chunk[chunk_off];
            }
        }
        return "?unknown-symbol?";
    }
}

intptr_t scheme_symbol_to_string(intptr_t sym) {
    const char* name = get_symbol_name(sym);
    int len = strlen(name);
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    uint8_t* free_ptr = r15;
    if (free_ptr + total_bytes > r14) {
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, len, 0);
        char* dest = (char*)(oldgen_obj - 1);
        memcpy(dest, name, len);
        dest[len] = '\0';
        return oldgen_obj;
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
    const char* s = (const char*)UNTAG_HEAP_PTR(str);
    return get_symbol(s);
}

intptr_t scheme_symbol_hash(intptr_t sym) {
    uint64_t val = (uint64_t)sym;
    val = (val ^ (val >> 30)) * 0xbf58476d1ce4e5b9ULL;
    val = (val ^ (val >> 27)) * 0x94d049bb133111ebULL;
    val = val ^ (val >> 31);
    uint64_t tagged_int = ((val & 0x1FFFFFFFFFFFFFFFULL) << FIXNUM_SHIFT) | FIXNUM_TAG;
    return (intptr_t)tagged_int;
}

intptr_t scheme_string_length(intptr_t str) {
    uint64_t header = GET_OBJECT_HEADER(str);
    uint64_t len = GET_PAYLOAD_SIZE(header);
    return TAG_FIXNUM(len);
}

intptr_t scheme_string_ref_int(intptr_t str, intptr_t k) {
    const char* s = (const char*)UNTAG_HEAP_PTR(str);
    int index = UNTAG_FIXNUM(k);
    uint64_t header = GET_OBJECT_HEADER(str);
    uint64_t len = GET_PAYLOAD_SIZE(header);
    if (index < 0 || index >= len) {
        fprintf(stderr, "Fatal: string-ref index %d out of bounds (len %ld)\n", index, (long)len);
        exit(1);
    }
    return TAG_FIXNUM((uint8_t)s[index]);
}

intptr_t scheme_string_set_int(intptr_t str, intptr_t k, intptr_t char_code) {
    char* s = (char*)UNTAG_HEAP_PTR(str);
    int index = UNTAG_FIXNUM(k);
    char val = (char)UNTAG_FIXNUM(char_code);
    uint64_t header = GET_OBJECT_HEADER(str);
    uint64_t len = GET_PAYLOAD_SIZE(header);
    if (index < 0 || index >= len) {
        fprintf(stderr, "Fatal: string-set! index %d out of bounds (len %ld)\n", index, (long)len);
        exit(1);
    }
    s[index] = val;
    return SCHEME_VOID_VAL;
}

intptr_t scheme_write_char_int(intptr_t code) {
    char c = (char)(code >> 3);
    putchar(c);
    return SCHEME_FALSE_VAL;
}

intptr_t scheme_sys_open(intptr_t path_str, intptr_t flags, intptr_t mode) {
    if ((path_str & 7) != 1) return SCHEME_FIXNUM_VAL(-1);
    uint64_t* hdr = (uint64_t*)((uint8_t*)(path_str - 1) - 8);
    if ((*hdr & 15) != 2) return SCHEME_FIXNUM_VAL(-1);
    const char* path = (const char*)(path_str - 1);
    char* path_copy = strdup(path);
    
    int c_flags = flags >> 3;
    int c_mode = mode >> 3;
    scheme_enter_blocking_call();
    int fd = open(path_copy, c_flags, c_mode);
    scheme_exit_blocking_call();
    free(path_copy);
    return TAG_FIXNUM(fd);
}

intptr_t scheme_sys_read(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val) {
    int fd = UNTAG_FIXNUM(fd_val);
    if ((bv_val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return SCHEME_FIXNUM_VAL(-1);
    uint64_t hdr = GET_OBJECT_HEADER(bv_val);
    if ((hdr & HEAP_TYPE_MASK) != TYPE_BYTEVECTOR) return SCHEME_FIXNUM_VAL(-1);
    
    int offset = UNTAG_FIXNUM(offset_val);
    int count = UNTAG_FIXNUM(count_val);
    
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
        uint8_t* bv_payload = (uint8_t*)UNTAG_HEAP_PTR(updated_bv_val);
        memcpy(bv_payload + offset, temp_buf, bytes_read);
    }
    
    free(temp_buf);
    return TAG_FIXNUM(bytes_read);
}

intptr_t scheme_sys_write(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val) {
    int fd = UNTAG_FIXNUM(fd_val);
    if ((bv_val & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
        fprintf(stderr, "scheme_sys_write error: bv_val tag is not 1 (got %ld)\n", bv_val & HEAP_PTR_MASK);
        return SCHEME_FIXNUM_VAL(-1);
    }
    uint64_t hdr = GET_OBJECT_HEADER(bv_val);
    if ((hdr & HEAP_TYPE_MASK) != TYPE_BYTEVECTOR) {
        fprintf(stderr, "scheme_sys_write error: bv_val type is not TYPE_BYTEVECTOR (got %ld)\n", hdr & HEAP_TYPE_MASK);
        return SCHEME_FIXNUM_VAL(-1);
    }
    
    int offset = UNTAG_FIXNUM(offset_val);
    int count = UNTAG_FIXNUM(count_val);
    
    uint8_t* temp_buf = malloc(count);
    if (!temp_buf) {
        fprintf(stderr, "Fatal: Out of memory in sys_write temp buffer!\n");
        exit(1);
    }
    memcpy(temp_buf, (uint8_t*)UNTAG_HEAP_PTR(bv_val) + offset, count);
    
    scheme_enter_blocking_call();
    int bytes_written = write(fd, temp_buf, count);
    scheme_exit_blocking_call();
    if (bytes_written < 0) {
        fprintf(stderr, "scheme_sys_write error: fd=%d offset=%d count=%d err=%s\n", fd, offset, count, strerror(errno));
    }
    
    free(temp_buf);
    return TAG_FIXNUM(bytes_written);
}

intptr_t scheme_sys_close(intptr_t fd_val) {
    int fd = UNTAG_FIXNUM(fd_val);
    scheme_enter_blocking_call();
    int res = close(fd);
    scheme_exit_blocking_call();
    return TAG_FIXNUM(res);
}

intptr_t scheme_string_equal(intptr_t s1, intptr_t s2) {
    if (s1 == s2) return SCHEME_TRUE_VAL;
    if ((s1 & HEAP_PTR_MASK) != HEAP_PTR_TAG || (s2 & HEAP_PTR_MASK) != HEAP_PTR_TAG) return SCHEME_FALSE_VAL;
    uint64_t h1 = GET_OBJECT_HEADER(s1);
    uint64_t h2 = GET_OBJECT_HEADER(s2);
    if ((h1 & HEAP_TYPE_MASK) != TYPE_STRING || (h2 & HEAP_TYPE_MASK) != TYPE_STRING) return SCHEME_FALSE_VAL;
    if (h1 != h2) return SCHEME_FALSE_VAL;
    uint64_t len = GET_PAYLOAD_SIZE(h1);
    char* str1 = (char*)UNTAG_HEAP_PTR(s1);
    char* str2 = (char*)UNTAG_HEAP_PTR(s2);
    if (memcmp(str1, str2, len) == 0) return SCHEME_TRUE_VAL;
    return SCHEME_FALSE_VAL;
}

void scheme_display(intptr_t val) {
    print_value(val);
}

void print_value(intptr_t val) {
    if (val == SCHEME_FALSE_VAL) {
        printf("#f");
    } else if (val == SCHEME_TRUE_VAL) {
        printf("#t");
    } else if (val == SCHEME_NIL_VAL) {
        printf("()");
    } else if (val == SCHEME_EOF_VAL) {
        printf("#<eof>");
    } else if (val == SCHEME_VOID_VAL) {
        printf("#<void>");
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
        } else if (type == TYPE_BIGNUM) {
            bignum_print(val);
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
        } else if (type == TYPE_C_POINTER) {
            void* ptr = *(void**)(val - HEAP_PTR_TAG);
            printf("#<c-pointer %p>", ptr);
        } else {
            printf("#<procedure>");
        }
    } else if ((val & 0xFF) == 0x1F) {
        printf("%s", get_symbol_name(val));
    } else {
        printf("Unknown tagged value: %p", (void*)val);
    }
}

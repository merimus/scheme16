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

__attribute__((weak)) void scheme_nursery_oom(void) {
    fprintf(stderr, "Runtime Error: Nursery Out of Memory after Garbage Collection.\n");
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
    thread_t* self = current_thread_descriptor;
    if (self && self->remembered_set_base && self->remembered_set_count_ptr) {
        intptr_t idx = *(self->remembered_set_count_ptr);
        if (idx < REMEMBERED_SET_CAPACITY) {
            self->remembered_set_base[idx] = slot;
            *(self->remembered_set_count_ptr) = idx + 1;
        }
    }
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

static inline intptr_t allocate_raw_string(size_t len, uint64_t asid, int can_minor_gc, char** out_buf) {
    size_t aligned_len = ((len + 1) + 7) & ~(size_t)7;
    size_t total_bytes = 8 + aligned_len;
    uint64_t nursery_size = nursery_end - nursery_start;
    uint8_t* free_ptr = r15;

    if (can_minor_gc && total_bytes <= (nursery_size / 2) && free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
    }

    if (total_bytes > (nursery_size / 2) || free_ptr + total_bytes > r14) {
        intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_STRING, len, asid);
        char* dest = (char*)UNTAG_HEAP_PTR(oldgen_obj);
        dest[len] = '\0';
        if (out_buf) *out_buf = dest;
        return oldgen_obj;
    }

    *(uint64_t*)free_ptr = MAKE_HEADER(len, TYPE_STRING, asid);
    char* dest = (char*)(free_ptr + 8);
    memset(dest, 0, aligned_len);
    r15 = free_ptr + total_bytes;
    if (out_buf) *out_buf = dest;
    return (intptr_t)dest | HEAP_PTR_TAG;
}

intptr_t allocate_string(const char* str) {
    size_t len = strlen(str);
    char* dest;
    intptr_t obj = allocate_raw_string(len, 0, 0, &dest);
    memcpy(dest, str, len);
    dest[len] = '\0';
    return obj;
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

    char* dest;
    intptr_t obj = allocate_raw_string(total_len, 0, 1, &dest);
    memcpy(dest, (const void*)UNTAG_HEAP_PTR(*str1_slot), len1);
    memcpy(dest + len1, (const void*)UNTAG_HEAP_PTR(*str2_slot), len2);
    dest[total_len] = '\0';
    return obj;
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

    char* dest;
    intptr_t obj = allocate_raw_string(len, 0, 1, &dest);
    memcpy(dest, (const uint8_t*)(*bv_slot - 1) + start, len);
    dest[len] = '\0';
    return obj;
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

intptr_t scheme_integer_to_flonum(intptr_t x) {
    if ((x & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - HEAP_PTR_TAG) - 8);
        if ((header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
            return x;
        }
    }
    return allocate_flonum(scheme_number_to_double(x), 0);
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
    return allocate_string(name);
}

intptr_t scheme_string_to_symbol(intptr_t str) {
    const char* s = (const char*)UNTAG_HEAP_PTR(str);
    return get_symbol(s);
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

void fprint_value(FILE* out, intptr_t val) {
    if (val == SCHEME_FALSE_VAL) {
        fputs("#f", out);
    } else if (val == SCHEME_TRUE_VAL) {
        fputs("#t", out);
    } else if (val == SCHEME_NIL_VAL) {
        fputs("()", out);
    } else if (val == SCHEME_EOF_VAL) {
        fputs("#<eof>", out);
    } else if (val == SCHEME_VOID_VAL) {
        fputs("#<void>", out);
    } else if (is_char(val)) {
        intptr_t c = val >> 3;
        if (c == '\n') {
            fputs("#\\newline", out);
        } else if (c == ' ') {
            fputs("#\\space", out);
        } else if (c == '\t') {
            fputs("#\\tab", out);
        } else if (c == '\r') {
            fputs("#\\return", out);
        } else {
            fprintf(out, "#\\%c", (char)c);
        }
    } else if ((val & HEAP_PTR_MASK) == 0) {
        fprintf(out, "%ld", val >> 3);
    } else if ((val & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = *(uint64_t*)((uint8_t*)(val - HEAP_PTR_TAG) - 8);
        uint64_t type = header & HEAP_TYPE_MASK;
        if (type == TYPE_PAIR) {
            intptr_t* pair = (intptr_t*)(val - HEAP_PTR_TAG);
            fputs("(", out);
            fprint_value(out, pair[0]);
            fputs(" . ", out);
            fprint_value(out, pair[1]);
            fputs(")", out);
        } else if (type == TYPE_STRING) {
            fprintf(out, "%s", (char*)(val - HEAP_PTR_TAG));
        } else if (type == TYPE_VECTOR) {
            intptr_t* payload = (intptr_t*)(val - HEAP_PTR_TAG);
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);
            uint64_t element_count = payload_size / 8;
            fputs("#(", out);
            for (uint64_t i = 0; i < element_count; i++) {
                fprint_value(out, payload[i]);
                if (i < element_count - 1) fputs(" ", out);
            }
            fputs(")", out);
        } else if (type == TYPE_BYTEVECTOR) {
            uint8_t* payload = (uint8_t*)(val - HEAP_PTR_TAG);
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);
            fputs("#u8(", out);
            for (uint64_t i = 0; i < payload_size; i++) {
                fprintf(out, "%d", payload[i]);
                if (i < payload_size - 1) fputs(" ", out);
            }
            fputs(")", out);
        } else if (type == TYPE_FLONUM) {
            double* ptr = (double*)(val - HEAP_PTR_TAG);
            fprintf(out, "%g", *ptr);
        } else if (type == TYPE_BIGNUM) {
            fbignum_print(out, val);
        } else if (type == TYPE_RATIONAL) {
            intptr_t* payload = (intptr_t*)(val - HEAP_PTR_TAG);
            fprint_value(out, payload[0]);
            fputs("/", out);
            fprint_value(out, payload[1]);
        } else if (type == TYPE_COMPLEX) {
            intptr_t* payload = (intptr_t*)(val - HEAP_PTR_TAG);
            fprint_value(out, payload[0]);
            intptr_t imag = payload[1];
            if ((imag & HEAP_PTR_MASK) == 0) {
                long imag_val = imag >> 3;
                if (imag_val >= 0) {
                    fputs("+", out);
                }
            } else if ((imag & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
                uint64_t imag_header = *(uint64_t*)((uint8_t*)(imag - HEAP_PTR_TAG) - 8);
                if ((imag_header & HEAP_TYPE_MASK) == TYPE_FLONUM) {
                    double imag_fl_val = *(double*)(imag - HEAP_PTR_TAG);
                    if (imag_fl_val >= 0.0) {
                        fputs("+", out);
                    }
                }
            }
            fprint_value(out, imag);
            fputs("i", out);
        } else if (type == TYPE_C_POINTER) {
            void* ptr = *(void**)(val - HEAP_PTR_TAG);
            fprintf(out, "#<c-pointer %p>", ptr);
        } else {
            fputs("#<procedure>", out);
        }
    } else if ((val & 0xFF) == 0x1F) {
        fprintf(out, "%s", get_symbol_name(val));
    } else {
        fprintf(out, "Unknown tagged value: %p", (void*)val);
    }
}

void print_value(intptr_t val) {
    fprint_value(stdout, val);
}

void scheme_error_begin(intptr_t msg) {
    fputs("ERROR: ", stderr);
    fprint_value(stderr, msg);
}

void scheme_error_end(intptr_t vals) {
    if (vals != SCHEME_NIL_VAL) {
        fputs(" ", stderr);
        fprint_value(stderr, vals);
    }
    fputc('\n', stderr);
    fflush(stderr);
    exit(1);
}

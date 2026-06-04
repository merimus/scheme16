#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <unistd.h>
#include <math.h>
#include <time.h>

// Heap tagging layouts
#define HEAP_PTR_TAG        1
#define HEAP_PTR_MASK       7

// Heap object header layout (post 4-bit tag migration)
#define HEAP_TYPE_SHIFT     4
#define HEAP_TYPE_MASK      15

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

// Extern metadata and frame trackers
extern intptr_t scheme_entry(void* nursery_start, void* nursery_end);
extern uint64_t scheme_stackmaps[];
void* scheme_stack_bottom = NULL;
intptr_t scheme_entry_frame_size = 0;
void scheme_collect_garbage(void);

// Generational Heap structures (Nursery + Two-space Old Generation)
uint8_t* nursery_start = NULL;
uint8_t* nursery_end = NULL;

uint8_t* old_gen_space1 = NULL;
uint8_t* old_gen_space2 = NULL;
uint64_t old_gen_size = 0;


uint8_t* old_gen_active_start = NULL;
uint8_t* old_gen_active_free = NULL;
uint8_t* old_gen_active_end = NULL;

uint8_t* old_gen_inactive_start = NULL;
uint8_t* old_gen_inactive_end = NULL;

// Remembered set for write barriers (Option B)
intptr_t** remembered_set = NULL;
intptr_t remembered_set_count = 0;
intptr_t remembered_set_capacity = 1048576; // 1M entries default

void scheme_remembered_set_overflow() {
    fprintf(stderr, "Fatal: Remembered set overflow! capacity = %ld\n", (long)remembered_set_capacity);
    exit(1);
}

int global_argc = 0;
char** global_argv = NULL;

// Global register variables for garbage collection/allocation tracking
register uint8_t* r15 asm("r15");
register uint8_t* r14 asm("r14");

#include <string.h>

#define MAX_DYNAMIC_SYMBOLS 65536
char* dynamic_symbols[MAX_DYNAMIC_SYMBOLS];
int dynamic_symbols_count = 0;

#define MAX_DYNAMIC_SO 256
uint64_t* dynamic_so_stackmaps[MAX_DYNAMIC_SO];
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

int next_char(FILE* stream) {
    int c;
    while (1) {
        c = getc(stream);
        if (c == EOF) return EOF;
        if (c == ';') {
            while (1) {
                c = getc(stream);
                if (c == '\n' || c == EOF) break;
            }
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
            continue;
        }
        break;
    }
    return c;
}

intptr_t allocate_string(const char* str) {
    uint8_t* free_ptr = r15;
    
    int len = strlen(str);
    int aligned_len = ((len + 1) + 7) & ~7;
    int total_bytes = 8 + aligned_len;
    
    if (free_ptr + total_bytes > r14) {
        fprintf(stderr, "Fatal: Nursery overflow in C reader allocating string! Run with larger nursery.\n");
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)((aligned_len << HEAP_TYPE_SHIFT) | TYPE_STRING);
    
    memset(free_ptr + 8, 0, aligned_len);
    strcpy((char*)(free_ptr + 8), str);
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t global_stdin_port = 47;  // #f
intptr_t global_stdout_port = 47; // #f

intptr_t scheme_current_input_port() {
    return global_stdin_port;
}

intptr_t scheme_current_output_port() {
    return global_stdout_port;
}

intptr_t scheme_set_current_input_port(intptr_t port) {
    intptr_t old = global_stdin_port;
    global_stdin_port = port;
    return old;
}

intptr_t scheme_set_current_output_port(intptr_t port) {
    intptr_t old = global_stdout_port;
    global_stdout_port = port;
    return old;
}

intptr_t allocate_port(FILE* fp, intptr_t name) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 24 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow allocating Port after GC!\n");
            exit(1);
        }
    }
    *(uint64_t*)free_ptr = (16ULL << HEAP_TYPE_SHIFT) | TYPE_PORT;
    *(FILE**)(free_ptr + 8) = fp;
    *(intptr_t*)(free_ptr + 16) = name;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 24;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

void scheme_init_ports() {
    intptr_t stdin_name = allocate_string("<stdin>");
    intptr_t stdout_name = allocate_string("<stdout>");
    global_stdin_port = allocate_port(stdin, stdin_name);
    global_stdout_port = allocate_port(stdout, stdout_name);
}


intptr_t scheme_string_append(intptr_t str1_val, intptr_t str2_val) {
    const char* str1 = (const char*)(str1_val - 1);
    const char* str2 = (const char*)(str2_val - 1);
    int len1 = strlen(str1);
    int len2 = strlen(str2);
    
    char* buf = malloc(len1 + len2 + 1);
    if (!buf) {
        fprintf(stderr, "Fatal: malloc failed in scheme_string_append\n");
        exit(1);
    }
    strcpy(buf, str1);
    strcat(buf, str2);
    
    intptr_t res = allocate_string(buf);
    free(buf);
    return res;
}

intptr_t scheme_code_to_string(intptr_t code_val) {
    long code = code_val >> 3;
    char buf[2];
    buf[0] = (char)code;
    buf[1] = '\0';
    return allocate_string(buf);
}



intptr_t scheme_make_vector(intptr_t size, intptr_t init_val) {
    uint8_t* free_ptr = r15;
    intptr_t element_count = size >> 3;
    intptr_t payload_bytes = element_count * 8;
    intptr_t total_bytes = 8 + payload_bytes;
    
    if (free_ptr + total_bytes > r14) {
        fprintf(stderr, "Fatal: Nursery overflow allocating vector of size %ld!\n", (long)element_count);
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)((payload_bytes << HEAP_TYPE_SHIFT) | TYPE_VECTOR);
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    for (intptr_t i = 0; i < element_count; i++) {
        payload[i] = init_val;
    }
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t scheme_make_bytevector(intptr_t size, intptr_t init_val) {
    uint8_t* free_ptr = r15;
    intptr_t byte_count = size >> 3;
    intptr_t aligned_bytes = (byte_count + 7) & ~7;
    intptr_t total_bytes = 8 + aligned_bytes;
    
    if (free_ptr + total_bytes > r14) {
        fprintf(stderr, "Fatal: Nursery overflow allocating bytevector of size %ld!\n", (long)byte_count);
        exit(1);
    }
    
    *(uint64_t*)free_ptr = (uint64_t)((byte_count << HEAP_TYPE_SHIFT) | TYPE_BYTEVECTOR);
    uint8_t* payload = free_ptr + 8;
    uint8_t raw_byte = (uint8_t)(init_val >> 3);
    memset(payload, raw_byte, aligned_bytes);
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t allocate_flonum(double val) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 16 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 16 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow allocating flonum after GC!\n");
            exit(1);
        }
    }
    *(uint64_t*)free_ptr = (8ULL << HEAP_TYPE_SHIFT) | TYPE_FLONUM;
    *(double*)(free_ptr + 8) = val;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 16;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t scheme_current_second(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_REALTIME, &ts) != 0) {
        return allocate_flonum(0.0);
    }
    return allocate_flonum(ts.tv_sec + (double)ts.tv_nsec / 1000000000.0);
}

intptr_t scheme_current_jiffy(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    int64_t jiffies = (int64_t)ts.tv_sec * 1000000 + (int64_t)ts.tv_nsec / 1000;
    return (jiffies << 4);
}

intptr_t allocate_rational(intptr_t num, intptr_t den) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 24 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow allocating Rational after GC!\n");
            exit(1);
        }
    }
    *(uint64_t*)free_ptr = (16ULL << HEAP_TYPE_SHIFT) | TYPE_RATIONAL;
    *(intptr_t*)(free_ptr + 8) = num;
    *(intptr_t*)(free_ptr + 16) = den;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 24;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t allocate_complex(intptr_t real, intptr_t imag) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 24 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow allocating Complex after GC!\n");
            exit(1);
        }
    }
    *(uint64_t*)free_ptr = (16ULL << HEAP_TYPE_SHIFT) | TYPE_COMPLEX;
    *(intptr_t*)(free_ptr + 8) = real;
    *(intptr_t*)(free_ptr + 16) = imag;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 24;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

intptr_t scheme_rational_p(intptr_t x) {
    if ((x & 7) == 0) return 111; // #t
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        uint64_t type = header & 15;
        if (type == 8) return 111; // #t
    }
    return 47; // #f
}

intptr_t scheme_real_p(intptr_t x) {
    if ((x & 7) == 0) return 111; // #t
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        uint64_t type = header & 15;
        if (type == 8 || type == 6) return 111; // #t (Rational or Flonum)
    }
    return 47; // #f
}

intptr_t scheme_complex_p(intptr_t x) {
    if ((x & 7) == 0) return 111; // #t
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        uint64_t type = header & 15;
        if (type == 8 || type == 6 || type == 9) return 111; // #t (Rational, Flonum, Complex)
    }
    return 47; // #f
}

intptr_t scheme_numerator(intptr_t x) {
    if ((x & 7) == 0) return x;
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 8) {
            intptr_t* payload = (intptr_t*)(x - 1);
            return payload[0];
        }
    }
    fprintf(stderr, "Error: numerator expects rational number\n");
    exit(1);
}

intptr_t scheme_denominator(intptr_t x) {
    if ((x & 7) == 0) return 8; // exact fixnum 1 (1 << 3 = 8)
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 8) {
            intptr_t* payload = (intptr_t*)(x - 1);
            return payload[1];
        }
    }
    fprintf(stderr, "Error: denominator expects rational number\n");
    exit(1);
}

intptr_t scheme_real_part(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 9) {
            intptr_t* payload = (intptr_t*)(x - 1);
            return payload[0];
        }
    }
    return x;
}

intptr_t scheme_imag_part(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        uint64_t type = header & 15;
        if (type == 9) {
            intptr_t* payload = (intptr_t*)(x - 1);
            return payload[1];
        } else if (type == 6) {
            return allocate_flonum(0.0);
        }
    }
    return 0; // exact fixnum 0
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

intptr_t scheme_sin(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(sin(val));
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
            return allocate_flonum(cos(val));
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
            return allocate_flonum(tan(val));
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
            return allocate_flonum(asin(val));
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
            return allocate_flonum(acos(val));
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
            return allocate_flonum(atan(val));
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
    return allocate_flonum(atan2(dy, dx));
}

intptr_t scheme_log(intptr_t x) {
    if ((x & 7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(x - 1) - 8);
        if ((header & 15) == 6) {
            double val = *(double*)(x - 1);
            return allocate_flonum(log(val));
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
            return allocate_flonum(exp(val));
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
            return allocate_flonum(sqrt(val));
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
    return allocate_flonum((double)val);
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

intptr_t list_to_vector(intptr_t list_val) {
    intptr_t len = 0;
    intptr_t curr = list_val;
    while (curr != 19) {
        if ((curr & 7) != 1) {
            fprintf(stderr, "Parser Error: Invalid list structure in vector conversion\n");
            exit(1);
        }
        intptr_t* pair = (intptr_t*)(curr - 1);
        len++;
        curr = pair[1];
    }
    intptr_t vec = scheme_make_vector(len << 3, 47);
    intptr_t* payload = (intptr_t*)(vec & ~7);
    curr = list_val;
    for (intptr_t i = 0; i < len; i++) {
        intptr_t* pair = (intptr_t*)(curr - 1);
        payload[i] = pair[0];
        curr = pair[1];
    }
    return vec;
}

intptr_t list_to_bytevector(intptr_t list_val) {
    intptr_t len = 0;
    intptr_t curr = list_val;
    while (curr != 19) {
        if ((curr & 7) != 1) {
            fprintf(stderr, "Parser Error: Invalid list structure in bytevector conversion\n");
            exit(1);
        }
        intptr_t* pair = (intptr_t*)(curr - 1);
        len++;
        curr = pair[1];
    }
    intptr_t bv = scheme_make_bytevector(len << 3, 0);
    uint8_t* payload = (uint8_t*)(bv & ~7);
    curr = list_val;
    for (intptr_t i = 0; i < len; i++) {
        intptr_t* pair = (intptr_t*)(curr - 1);
        intptr_t item = pair[0];
        if ((item & 7) != 0) {
            fprintf(stderr, "Parser Error: Bytevector element must be an integer\n");
            exit(1);
        }
        payload[i] = (uint8_t)(item >> 3);
        curr = pair[1];
    }
    return bv;
}

intptr_t parse_datum(FILE* stream) {
    int c = next_char(stream);
    if (c == EOF) return 63;
    
    if (c == '"') {
        char str_buf[4096];
        int str_len = 0;
        while (1) {
            int next_c = getc(stream);
            if (next_c == EOF) {
                fprintf(stderr, "Parser Error: Unterminated string literal\n");
                exit(1);
            }
            if (next_c == '"') {
                break;
            }
            if (next_c == '\\') {
                int escape_c = getc(stream);
                if (escape_c == 'n') {
                    next_c = '\n';
                } else if (escape_c == 't') {
                    next_c = '\t';
                } else if (escape_c == '"') {
                    next_c = '"';
                } else if (escape_c == '\\') {
                    next_c = '\\';
                } else {
                    next_c = escape_c;
                }
            }
            if (str_len < 4095) {
                str_buf[str_len++] = next_c;
            }
        }
        str_buf[str_len] = '\0';
        return allocate_string(str_buf);
    }
    
    if (c == '#') {
        int c2 = getc(stream);
        if (c2 == 't') return 111;
        if (c2 == 'f') return 47;
        if (c2 == '\\') {
            int c3 = getc(stream);
            if (c3 == EOF) {
                fprintf(stderr, "Parser Error: Unterminated character literal\n");
                exit(1);
            }
            
            int next_c = getc(stream);
            if (next_c == EOF || next_c == ' ' || next_c == '\t' || next_c == '\n' || next_c == '\r' ||
                next_c == '(' || next_c == ')' || next_c == ';' || next_c == '\'' ||
                next_c == '`' || next_c == ',') {
                if (next_c != EOF) {
                    ungetc(next_c, stream);
                }
                return (intptr_t)((uint8_t)c3 << 3);
            }
            
            char char_name[64];
            char_name[0] = c3;
            char_name[1] = next_c;
            int char_len = 2;
            while (1) {
                int next_c2 = getc(stream);
                if (next_c2 == EOF) break;
                if (next_c2 == ' ' || next_c2 == '\t' || next_c2 == '\n' || next_c2 == '\r' ||
                    next_c2 == '(' || next_c2 == ')' || next_c2 == ';' || next_c2 == '\'' ||
                    next_c2 == '`' || next_c2 == ',') {
                    ungetc(next_c2, stream);
                    break;
                }
                if (char_len < 63) {
                    char_name[char_len++] = next_c2;
                }
            }
            char_name[char_len] = '\0';
            
            if (strcmp(char_name, "space") == 0) return (intptr_t)(' ' << 3);
            if (strcmp(char_name, "newline") == 0) return (intptr_t)('\n' << 3);
            if (strcmp(char_name, "tab") == 0) return (intptr_t)('\t' << 3);
            if (strcmp(char_name, "return") == 0) return (intptr_t)('\r' << 3);
            
            fprintf(stderr, "Parser Error: Unknown character literal name #\\%s\n", char_name);
            exit(1);
        }
        if (c2 == '(') {
            int c3 = next_char(stream);
            if (c3 == ')') {
                return scheme_make_vector(0, 47);
            }
            ungetc(c3, stream);
            intptr_t head = 19;
            intptr_t tail = 19;
            intptr_t car_val = parse_datum(stream);
            head = allocate_pair(car_val, 19);
            tail = head;
            while (1) {
                int c4 = next_char(stream);
                if (c4 == ')') {
                    break;
                }
                ungetc(c4, stream);
                intptr_t next_val = parse_datum(stream);
                intptr_t next_pair = allocate_pair(next_val, 19);
                intptr_t* tail_pair = (intptr_t*)(tail - 1);
                tail_pair[1] = next_pair;
                tail = next_pair;
            }
            return list_to_vector(head);
        }
        if (c2 == 'u') {
            int c3 = getc(stream);
            int c4 = getc(stream);
            if (c3 == '8' && c4 == '(') {
                int c5 = next_char(stream);
                if (c5 == ')') {
                    return scheme_make_bytevector(0, 0);
                }
                ungetc(c5, stream);
                intptr_t head = 19;
                intptr_t tail = 19;
                intptr_t car_val = parse_datum(stream);
                head = allocate_pair(car_val, 19);
                tail = head;
                while (1) {
                    int c6 = next_char(stream);
                    if (c6 == ')') {
                        break;
                    }
                    ungetc(c6, stream);
                    intptr_t next_val = parse_datum(stream);
                    intptr_t next_pair = allocate_pair(next_val, 19);
                    intptr_t* tail_pair = (intptr_t*)(tail - 1);
                    tail_pair[1] = next_pair;
                    tail = next_pair;
                }
                return list_to_bytevector(head);
            }
        }
        fprintf(stderr, "Parser Error: Invalid immediate prefix #%c\n", c2);
        exit(1);
    }
    
    if (c == '(') {
        int c2 = next_char(stream);
        if (c2 == ')') {
            return 19;
        }
        ungetc(c2, stream);
        intptr_t head = 19;
        intptr_t tail = 19;
        intptr_t car_val = parse_datum(stream);
        head = allocate_pair(car_val, 19);
        tail = head;
        while (1) {
            int c3 = next_char(stream);
            if (c3 == ')') {
                break;
            }
            if (c3 == '.') {
                int next_c = getc(stream);
                if (next_c == ' ' || next_c == '\t' || next_c == '\n' || next_c == '\r') {
                    intptr_t cdr_val = parse_datum(stream);
                    int closing = next_char(stream);
                    if (closing != ')') {
                        fprintf(stderr, "Parser Error: Expected closing parenthesis after dotted tail, got '%c'\n", closing);
                        exit(1);
                    }
                    intptr_t* tail_pair = (intptr_t*)(tail - 1);
                    tail_pair[1] = cdr_val;
                    break;
                } else {
                    ungetc(next_c, stream);
                    ungetc('.', stream);
                }
            } else {
                ungetc(c3, stream);
            }
            intptr_t next_val = parse_datum(stream);
            intptr_t next_pair = allocate_pair(next_val, 19);
            intptr_t* tail_pair = (intptr_t*)(tail - 1);
            tail_pair[1] = next_pair;
            tail = next_pair;
        }
        return head;
    }
    
    if (c == '\'') {
        intptr_t quoted = parse_datum(stream);
        intptr_t quote_sym = get_symbol("quote");
        return allocate_pair(quote_sym, allocate_pair(quoted, 19));
    }
    
    if (c == '`') {
        intptr_t quasiquoted = parse_datum(stream);
        intptr_t quasiquote_sym = get_symbol("quasiquote");
        return allocate_pair(quasiquote_sym, allocate_pair(quasiquoted, 19));
    }
    
    if (c == ',') {
        int next_c = getc(stream);
        if (next_c == '@') {
            intptr_t unquoted = parse_datum(stream);
            intptr_t unquote_splicing_sym = get_symbol("unquote-splicing");
            return allocate_pair(unquote_splicing_sym, allocate_pair(unquoted, 19));
        } else {
            ungetc(next_c, stream);
            intptr_t unquoted = parse_datum(stream);
            intptr_t unquote_sym = get_symbol("unquote");
            return allocate_pair(unquote_sym, allocate_pair(unquoted, 19));
        }
    }
    
    char buf[256];
    int len = 0;
    buf[len++] = c;
    while (1) {
        int next_c = getc(stream);
        if (next_c == EOF) break;
        if (next_c == ' ' || next_c == '\t' || next_c == '\n' || next_c == '\r' ||
            next_c == '(' || next_c == ')' || next_c == ';' || next_c == '\'' ||
            next_c == '`' || next_c == ',') {
            ungetc(next_c, stream);
            break;
        }
        if (len < 255) {
            buf[len++] = next_c;
        }
    }
    buf[len] = '\0';
    
    if (strcmp(buf, "+nan.0") == 0 || strcmp(buf, "-nan.0") == 0 || strcmp(buf, "nan.0") == 0) {
        return allocate_flonum(NAN);
    }
    if (strcmp(buf, "+inf.0") == 0 || strcmp(buf, "inf.0") == 0) {
        return allocate_flonum(INFINITY);
    }
    if (strcmp(buf, "-inf.0") == 0) {
        return allocate_flonum(-INFINITY);
    }

    char* endptr_long;
    long val = strtol(buf, &endptr_long, 10);
    if (*endptr_long == '\0') {
        return (intptr_t)(val << 3);
    }
    char* endptr_double;
    double fval = strtod(buf, &endptr_double);
    if (*endptr_double == '\0') {
        return allocate_flonum(fval);
    }
    return get_symbol(buf);
}

intptr_t scheme_read_datum() {
    intptr_t res = parse_datum(stdin);
    while (1) {
        int c = getc(stdin);
        if (c == ' ' || c == '\t') {
            continue;
        }
        if (c == '\n') {
            break;
        }
        if (c == '\r') {
            int c2 = getc(stdin);
            if (c2 != '\n') {
                ungetc(c2, stdin);
            }
            break;
        }
        if (c != EOF) {
            ungetc(c, stdin);
        }
        break;
    }
    return res;
}

intptr_t scheme_read_file(intptr_t filepath_str) {
    const char* filepath = (const char*)(filepath_str - 1);
    FILE* f = fopen(filepath, "r");
    if (!f) {
        return 47; // #f (failure)
    }
    
    // Save/restore nursery allocation registers around I/O if needed, but GC is safe point driven.
    intptr_t head = 19; // '()
    intptr_t tail = 19;
    while (1) {
        intptr_t val = parse_datum(f);
        if (val == 63) { // EOF
            break;
        }
        
        // Wrap allocation inside our GCSE safe structure
        intptr_t next_pair = allocate_pair(val, 19);
        if (head == 19) {
            head = next_pair;
        } else {
            intptr_t* tail_pair = (intptr_t*)(tail - 1);
            tail_pair[1] = next_pair;
        }
        tail = next_pair;
    }
    fclose(f);
    return head;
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
    int id = sym >> 8;
    extern const char* symbol_names[];
    int static_count = 0;
    for (int i = 0; symbol_names[i] != NULL; i++) {
        static_count++;
    }
    if (id < static_count) {
        return symbol_names[id];
    } else {
        return dynamic_symbols[id - static_count];
    }
}

intptr_t scheme_symbol_to_string(intptr_t sym) {
    const char* name = get_symbol_name(sym);
    int len = strlen(name);
    int payload_words = (len + 8) / 8;
    int total_bytes = (payload_words + 1) * 8;
    
    uint64_t* str_obj = (uint64_t*)r15;
    uint64_t header = ((uint64_t)(payload_words * 8) << HEAP_TYPE_SHIFT) | TYPE_STRING;
    str_obj[0] = header;
    char* dest = (char*)&str_obj[1];
    strcpy(dest, name);
    
    intptr_t res = (intptr_t)&str_obj[1] | HEAP_PTR_TAG;
    r15 += total_bytes;
    return res;
}

intptr_t scheme_string_to_symbol(intptr_t str) {
    const char* s = (const char*)(str - 1);
    return get_symbol(s);
}

intptr_t scheme_string_length(intptr_t str) {
    const char* s = (const char*)(str - 1);
    int len = strlen(s);
    return (intptr_t)(len << 3);
}

intptr_t scheme_string_ref_int(intptr_t str, intptr_t k) {
    const char* s = (const char*)(str - 1);
    int index = k >> 3;
    return (intptr_t)((uint8_t)s[index] << 3);
}

intptr_t scheme_write_char_int(intptr_t code) {
    char c = (char)(code >> 3);
    putchar(c);
    return 47; // #f
}

intptr_t scheme_open_input_file(intptr_t path_str) {
    if ((path_str & 7) != 1) return 47; // #f
    uint64_t* hdr = (uint64_t*)((uint8_t*)(path_str - 1) - 8);
    if ((*hdr & 15) != 2) return 47; // #f
    const char* path = (const char*)(path_str - 1);
    FILE* fp = fopen(path, "r");
    if (!fp) return 47; // #f
    return allocate_port(fp, path_str);
}

intptr_t scheme_open_output_file(intptr_t path_str) {
    if ((path_str & 7) != 1) return 47; // #f
    uint64_t* hdr = (uint64_t*)((uint8_t*)(path_str - 1) - 8);
    if ((*hdr & 15) != 2) return 47; // #f
    const char* path = (const char*)(path_str - 1);
    FILE* fp = fopen(path, "w");
    if (!fp) return 47; // #f
    return allocate_port(fp, path_str);
}

intptr_t scheme_close_port(intptr_t port_val) {
    if ((port_val & 7) != 1) return 79; // #<void>
    uint64_t* hdr = (uint64_t*)((uint8_t*)(port_val - 1) - 8);
    if ((*hdr & 15) != 7) return 79; // #<void>
    FILE** fp_ptr = (FILE**)(port_val - 1);
    if (*fp_ptr) {
        fclose(*fp_ptr);
        *fp_ptr = NULL;
    }
    return 79;
}

intptr_t scheme_is_port(intptr_t val) {
    if ((val & 7) != 1) return 47; // #f
    uint64_t* hdr = (uint64_t*)((uint8_t*)(val - 1) - 8);
    if ((*hdr & 15) == 7) {
        return 111; // #t
    }
    return 47; // #f
}

intptr_t scheme_is_eof_object(intptr_t val) {
    if (val == 63) {
        return 111; // #t
    }
    return 47; // #f
}

intptr_t scheme_read_char(intptr_t port_val) {
    if ((port_val & 7) != 1) return 63; // EOF
    uint64_t* hdr = (uint64_t*)((uint8_t*)(port_val - 1) - 8);
    if ((*hdr & 15) != 7) return 63; // EOF
    FILE** fp_ptr = (FILE**)(port_val - 1);
    if (!*fp_ptr) return 63; // EOF
    int c = fgetc(*fp_ptr);
    if (c == EOF) return 63; // EOF
    return (intptr_t)(c << 3);
}

intptr_t scheme_write_char(intptr_t code, intptr_t port_val) {
    if ((port_val & 7) != 1) return 47; // #f
    uint64_t* hdr = (uint64_t*)((uint8_t*)(port_val - 1) - 8);
    if ((*hdr & 15) != 7) return 47; // #f
    FILE** fp_ptr = (FILE**)(port_val - 1);
    if (!*fp_ptr) return 47; // #f
    char c = (char)(code >> 3);
    fputc(c, *fp_ptr);
    return 79; // #<void>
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
            uint64_t payload_size = header >> HEAP_TYPE_SHIFT;
            uint64_t element_count = payload_size / 8;
            printf("#(");
            for (uint64_t i = 0; i < element_count; i++) {
                print_value(payload[i]);
                if (i < element_count - 1) printf(" ");
            }
            printf(")");
        } else if (type == TYPE_BYTEVECTOR) {
            uint8_t* payload = (uint8_t*)(val - HEAP_PTR_TAG);
            uint64_t payload_size = header >> HEAP_TYPE_SHIFT;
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

stackmap_entry_t* get_stackmap_entry(void* ret_addr) {
    uint64_t map_count = scheme_stackmaps[0];
    stackmap_entry_t* entries = (stackmap_entry_t*)&scheme_stackmaps[1];
    for (uint64_t i = 0; i < map_count; i++) {
        if (entries[i].label == ret_addr) {
            return &entries[i];
        }
    }
    
    for (int j = 0; j < dynamic_so_count; j++) {
        uint64_t* maps = dynamic_so_stackmaps[j];
        uint64_t dynamic_count = maps[0];
        stackmap_entry_t* d_entries = (stackmap_entry_t*)&maps[1];
        for (uint64_t i = 0; i < dynamic_count; i++) {
            if (d_entries[i].label == ret_addr) {
                return &d_entries[i];
            }
        }
    }
    
    return NULL; // Not found
}

void scheme_trigger_stackmap_dump() {
    void* rbp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    
    printf("--- Stackmap Dump Start ---\n");
    
    void** callee_frame = (void**)rbp_val;
    void** curr = (void**)callee_frame[0]; // Scheme frame
    
    while (curr != NULL) {
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);
        
        if (sm != NULL) {
            printf("Frame Safe Point RetAddr: %p\n", ret_addr);
            printf("Active Local Slots Count: %ld, FrameSize: %ld, ArgSlots: %ld\n",
                   (long)sm->local_count, (long)sm->frame_size_in_words, (long)sm->arg_count);
            
            for (uint64_t j = 0; j < sm->local_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if ((val & 7) == 1) {
                    printf("  Local Slot [-%ld] ROOT Pointer: ", j + 1);
                    print_value(val);
                    printf("\n");
                }
            }
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                intptr_t val = *slot_ptr;
                if ((val & 7) == 1) {
                    printf("  Arg Slot [-%ld] ROOT Pointer: ", sm->frame_size_in_words + 1 + j);
                    print_value(val);
                    printf("\n");
                }
            }
        }
        
        if (curr == scheme_stack_bottom) {
            break;
        }
        callee_frame = curr;
        curr = (void**)curr[0];
    }
    printf("--- Stackmap Dump End ---\n\n");
}

int gc_verbose = -1;
int gc_validate = -1;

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
        extern char __executable_start[];
        extern char _end[];
        int in_nursery = (ptr >= nursery_start && ptr < nursery_end);
        int in_old_gen_active = (ptr >= old_gen_active_start && ptr < old_gen_active_end);
        int in_old_gen_inactive = (ptr >= old_gen_inactive_start && ptr < old_gen_inactive_end);
        int in_static_segment = (ptr >= (uint8_t*)__executable_start && ptr < (uint8_t*)_end);
        if (!in_nursery && !in_old_gen_active && !in_old_gen_inactive && !in_static_segment) {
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
                    fprintf(stderr, "GC ERROR: Forwarding pointer 0x%lx points outside Old Gen spaces (%s)\n", (unsigned long)f_val, context_msg);
                    valid = 0;
                }
            }
        } else { // Regular header
            uint64_t type = header & HEAP_TYPE_MASK;
            uint64_t payload_size = header >> HEAP_TYPE_SHIFT;

            if (type > 9) { // TYPE_COMPLEX is 9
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
    return (uint8_t*)ptr >= nursery_start && (uint8_t*)ptr < nursery_end;
}

int should_forward(void* ptr) {
    if ((uint8_t*)ptr >= nursery_start && (uint8_t*)ptr < nursery_end) {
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

uint64_t get_object_alloc_size(uint64_t type, uint64_t payload_size) {
    if (type == TYPE_BYTEVECTOR || type == TYPE_STRING) { // Bytevector & String: align size to 8-byte boundary
        return (payload_size + 7) & ~7;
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
    
    uint64_t payload_size = header >> HEAP_TYPE_SHIFT;
    uint64_t type = header & HEAP_TYPE_MASK;
    uint64_t alloc_size = get_object_alloc_size(type, payload_size);
    
    if (old_gen_active_free + alloc_size + 8 > old_gen_active_end) {
        fprintf(stderr, "Fatal Error: Out of memory (Old Gen space exhausted). Free=%p, End=%p, SizeNeeded=%ld\n",
                old_gen_active_free, old_gen_active_end, (long)(alloc_size + 8));
        exit(1);
    }
    
    // Copy header + payload (up to alloc_size) to Old Gen
    uint8_t* target_addr = old_gen_active_free;
    for (uint64_t i = 0; i < alloc_size + 8; i++) {
        target_addr[i] = ((uint8_t*)old_hdr_ptr)[i];
    }
    old_gen_active_free += (alloc_size + 8);
    if (gc_verbose == 1) {
        fprintf(stderr, "[GC] Promoted object from %p to %p, New Free=%p\n", old_ptr, target_addr, old_gen_active_free);
    }
    
    // New payload pointer
    intptr_t new_val = ((intptr_t)(target_addr + 8)) | HEAP_PTR_TAG;
    
    // Leave forwarding pointer in header word with bit 63 set
    *old_hdr_ptr = ((uint64_t)new_val) | (1ULL << 63);
    
    return new_val;
}

intptr_t scheme_current_handler = 47; // Default to #f (empty handler stack)

intptr_t allocate_pair(intptr_t car, intptr_t cdr);

void scheme_push_exception_handler(intptr_t handler) {
    scheme_current_handler = allocate_pair(handler, scheme_current_handler);
}

void scheme_pop_exception_handler() {
    if (scheme_current_handler != 47) { // not #f
        intptr_t* payload = (intptr_t*)(scheme_current_handler - 1);
        scheme_current_handler = payload[1]; // cdr
    }
}

intptr_t scheme_get_current_handler() {
    if (scheme_current_handler == 47) return 47; // #f
    intptr_t* payload = (intptr_t*)(scheme_current_handler - 1);
    return payload[0]; // car
}

void scheme_collect_garbage();

intptr_t scheme_capture_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr) {
    uint8_t* free_ptr = r15;
    
    // Calculate stack size to copy
    intptr_t stack_bytes = (uint8_t*)scheme_stack_bottom - (uint8_t*)scheme_rsp;
    if (stack_bytes < 0) {
        fprintf(stderr, "Fatal Error: Stack underflow/corruption in continuation capture!\n");
        exit(1);
    }
    
    int stack_words = stack_bytes / 8;
    int payload_words = 4 + stack_words;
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
    
    // Header: (payload_words * 8) << HEAP_TYPE_SHIFT | TYPE_CONTINUATION
    *(uint64_t*)free_ptr = (uint64_t)(((uint64_t)payload_words * 8 << HEAP_TYPE_SHIFT) | TYPE_CONTINUATION);
    
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    payload[0] = (intptr_t)scheme_rbp;
    payload[1] = (intptr_t)scheme_rsp;
    payload[2] = (intptr_t)stack_bytes;
    payload[3] = ret_addr;
    
    // Copy stack memory
    memcpy(&payload[4], scheme_rsp, stack_bytes);
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

void scheme_restore_continuation(intptr_t cont_obj, intptr_t val) {
    intptr_t* payload = (intptr_t*)(cont_obj - HEAP_PTR_TAG);
    intptr_t* scheme_rbp = (intptr_t*)payload[0];
    intptr_t* scheme_rsp = (intptr_t*)payload[1];
    intptr_t stack_bytes = payload[2];
    intptr_t ret_addr = payload[3];
    void* stack_src = &payload[4];
    
    asm volatile (
        "movq %0, %%rsi\n\t" // Source stack data
        "movq %1, %%rdi\n\t" // Destination stack (scheme_rsp)
        "movq %2, %%rcx\n\t" // Size in bytes
        "movq %1, %%rsp\n\t" // Temporarily switch %rsp to scheme_rsp (safe area for writes)
        "cld\n\t"
        "rep movsb\n\t"     // Copy saved stack in place
        "movq %4, %%rsp\n\t" // Restore actual stack pointer
        "movq %5, %%rbp\n\t" // Restore actual frame pointer
        "movq %6, %%rax\n\t" // Place return value in %rax
        "jmp *%7\n\t"        // Jump to captured return address!
        :
        : "r"(stack_src), "r"(scheme_rsp), "r"(stack_bytes), "r"(scheme_stack_bottom), "r"(scheme_rsp), "r"(scheme_rbp), "r"(val), "r"(ret_addr)
        : "rsi", "rdi", "rcx", "rax"
    );
}

void scheme_collect_garbage_internal() {
    uint8_t* initial_old_gen_active_free = old_gen_active_free;
    if (gc_verbose == -1) {
        gc_verbose = getenv("SCHEME16_GC_VERBOSE") ? 1 : 0;
    }
    fprintf(stderr, "[GC] Collection cycle started (Major=%d). Active Old Gen Free/End: %p/%p\n",
            gc_in_major_cycle, old_gen_active_free, old_gen_active_end);

    // Forward the global current exception handler if it points to the heap!
    extern intptr_t scheme_current_handler;
    if (is_heap_ptr(scheme_current_handler)) {
        validate_heap_pointer(scheme_current_handler, "global current exception handler during GC", &scheme_current_handler);
        scheme_current_handler = forward(scheme_current_handler);
    }

    // Forward standard input/output ports
    extern intptr_t global_stdin_port;
    extern intptr_t global_stdout_port;
    if (is_heap_ptr(global_stdin_port)) {
        validate_heap_pointer(global_stdin_port, "global stdin port during GC", &global_stdin_port);
        global_stdin_port = forward(global_stdin_port);
    }
    if (is_heap_ptr(global_stdout_port)) {
        validate_heap_pointer(global_stdout_port, "global stdout port during GC", &global_stdout_port);
        global_stdout_port = forward(global_stdout_port);
    }


    void* rbp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    
    // 1. Walk stack and forward direct root heap pointers
    void** callee_frame = (void**)rbp_val;
    void** curr = (void**)callee_frame[0]; // Scheme frame
    
    while (curr != NULL) {
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);
        
        if (sm != NULL) {
            if (gc_verbose == 1) {
                fprintf(stderr, "[GC Trace] Frame RBP: %p, RetAddr: %p, LocalSlots: %ld, FrameSize: %ld, ArgSlots: %ld\n",
                       curr, ret_addr, (long)sm->local_count, (long)sm->frame_size_in_words, (long)sm->arg_count);
                fflush(stderr);
            }
            // 1. Scan active local slots
            for (uint64_t j = 0; j < sm->local_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (gc_verbose == 1) {
                    fprintf(stderr, "  Local Slot %ld (%p): val=%ld (0x%lx) (is_heap=%d)\n", (long)j, slot_ptr, (long)val, (unsigned long)val, is_heap_ptr(val));
                    fflush(stderr);
                }
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack local slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
            // 2. Scan pushed argument slots
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                intptr_t val = *slot_ptr;
                if (gc_verbose == 1) {
                    fprintf(stderr, "  Arg Slot %ld (%p): val=%ld (0x%lx) (is_heap=%d)\n", (long)j, slot_ptr, (long)val, (unsigned long)val, is_heap_ptr(val));
                    fflush(stderr);
                }
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack arg slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
        } else {
            if (gc_verbose == 1) {
                fprintf(stderr, "[GC Trace] Frame RBP: %p, RetAddr: %p (No stackmap registered)\n", curr, ret_addr);
                fflush(stderr);
            }
        }
        
        if (curr == scheme_stack_bottom) {
            extern intptr_t scheme_entry_frame_size;
            if (gc_verbose == 1) {
                fprintf(stderr, "[GC Trace] Entry Frame RBP: %p, Scanning %ld slots\n", curr, (long)scheme_entry_frame_size);
                fflush(stderr);
            }
            for (intptr_t j = 0; j < scheme_entry_frame_size; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack entry slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
            break;
        }
        callee_frame = curr;
        curr = (void**)curr[0];
    }
    
    // 1.5 Walk Remembered Set (Minor GC only)
    if (!gc_in_major_cycle) {
        for (intptr_t i = 0; i < remembered_set_count; i++) {
            intptr_t* slot_ptr = remembered_set[i];
            intptr_t val = *slot_ptr;
            if (is_heap_ptr(val) && is_in_nursery((void*)(val - HEAP_PTR_TAG))) {
                validate_heap_pointer(val, "remembered set slot during GC", slot_ptr);
                *slot_ptr = forward(val);
            }
        }
    }
    
    // 2. Scan Old Gen to forward reachable child elements
    uint8_t* scan = gc_in_major_cycle ? old_gen_active_start : initial_old_gen_active_free;
    while (scan < old_gen_active_free) {
        uint64_t header = *(uint64_t*)scan;
        uint64_t payload_size = header >> HEAP_TYPE_SHIFT;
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
            // Continuation stack-walk
            intptr_t* scheme_rbp = (intptr_t*)payload[0];
            intptr_t* scheme_rsp = (intptr_t*)payload[1];
            
            uint8_t* stack_buf = (uint8_t*)&payload[4];
            intptr_t stack_offset = stack_buf - (uint8_t*)scheme_rsp;
            
            void** w_curr = (void**)scheme_rbp;
            void* curr_ret_addr = (void*)payload[3];
            
            while (w_curr != NULL) {
                void** curr_copied = (void**)((uint8_t*)w_curr + stack_offset);
                if (w_curr == (void**)scheme_stack_bottom) {
                    extern intptr_t scheme_entry_frame_size;
                    for (intptr_t j = 0; j < scheme_entry_frame_size; j++) {
                        intptr_t* slot_ptr = (intptr_t*)curr_copied - 1 - j;
                        intptr_t val = *slot_ptr;
                        if (is_heap_ptr(val)) {
                            validate_heap_pointer(val, "continuation stack entry slot during GC", slot_ptr);
                            *slot_ptr = forward(val);
                        }
                    }
                    break;
                }
                void* next_ret_addr = curr_copied[1];
                
                stackmap_entry_t* sm = get_stackmap_entry(curr_ret_addr);
                if (sm != NULL) {
                    // 1. Scan active local slots
                    for (uint64_t j = 0; j < sm->local_count; j++) {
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
        }

        
        uint64_t skip_size = get_object_alloc_size(type, payload_size);
        scan += (skip_size + 8);
    }
    
    remembered_set_count = 0;

    // 3. Reset nursery allocation registers in CPU context
    asm("movq %0, %%r15" : : "r"(nursery_start));
    asm("movq %0, %%r14" : : "r"(nursery_end));
}

void scheme_collect_garbage() {
    uint64_t nursery_size = nursery_end - nursery_start;
    if ((uint64_t)(old_gen_active_end - old_gen_active_free) < nursery_size) {
        fprintf(stderr, "[GC] Low Old Gen space. Running Major GC first...\n");
        scheme_collect_garbage_major();
        if ((uint64_t)(old_gen_active_end - old_gen_active_free) < nursery_size) {
            fprintf(stderr, "Fatal Error: Out of memory (Old Gen space too small even after Major GC).\n");
            exit(1);
        }
    }
    scheme_collect_garbage_internal();
}

void scheme_collect_garbage_major() {
    gc_in_major_cycle = 1;
    
    // Swap Old Gen active/inactive spaces
    uint8_t* temp_start = old_gen_active_start;
    uint8_t* temp_end = old_gen_active_end;
    
    old_gen_active_start = old_gen_inactive_start;
    old_gen_active_end = old_gen_inactive_end;
    old_gen_active_free = old_gen_active_start;
    
    old_gen_inactive_start = temp_start;
    old_gen_inactive_end = temp_end;
    
    scheme_collect_garbage_internal();
    
    gc_in_major_cycle = 0;
}

void scheme_collect_garbage_custom(intptr_t type, intptr_t debug_val) {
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
    if (is_debug) {
        gc_validate = 1;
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
    asm("movq %0, %%r14" : : "r"(nursery_end));
    
    gc_validate = old_gc_validate;
    
    if (is_debug) {
        uint64_t nursery_size = nursery_end - nursery_start;
        uint64_t nursery_used = r15 - nursery_start;
        uint64_t old_gen_used = old_gen_active_free - old_gen_active_start;
        uint64_t old_gen_total = old_gen_active_end - old_gen_active_start;
        fprintf(stderr, "[GC-DEBUG] After GC: Nursery Used: %lu/%lu B, Old Gen Used: %lu/%lu B\n", 
                (unsigned long)nursery_used, (unsigned long)nursery_size, (unsigned long)old_gen_used, (unsigned long)old_gen_total);
    }
}

intptr_t scheme_execute_repl_so(const char* so_path) {
    void* handle = dlopen(so_path, RTLD_NOW | RTLD_GLOBAL);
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
    
    uint64_t* so_maps = (uint64_t*)dlsym(handle, "scheme_stackmaps");
    int registered_index = -1;
    if (so_maps && dynamic_so_count < MAX_DYNAMIC_SO) {
        registered_index = dynamic_so_count;
        dynamic_so_stackmaps[dynamic_so_count++] = so_maps;
    }
    
    void* old_bottom = scheme_stack_bottom;
    intptr_t val = entry(nursery_start, nursery_end);
    scheme_stack_bottom = old_bottom;
    
    if (registered_index != -1) {
        dynamic_so_count--;
    }
    
    dlclose(handle);
    return val;
}

int main(int argc, char** argv) {
    // setbuf(stdout, NULL);
    global_argc = argc;
    global_argv = argv;
    uint64_t nursery_size = 1024 * 1024; // Default 1MB for general running
    char* env_size = getenv("SCHEME16_NURSERY_SIZE");
    if (env_size) {
        nursery_size = strtoull(env_size, NULL, 10);
    }
    
    nursery_start = malloc(nursery_size);
    nursery_end = nursery_start + nursery_size;
    
    old_gen_size = 8 * 1024 * 1024; // Default 8MB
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
            
            // Write expression to input file
            FILE* f = fopen("build/repl_input.scm", "w");
            if (!f) {
                perror("Error: Failed to open build/repl_input.scm");
                continue;
            }
            fprintf(f, "%s\n", input_buf);
            fclose(f);
            
            // Compile via current running executable
            char compile_cmd[2048];
            snprintf(compile_cmd, sizeof(compile_cmd), "SCHEME16_NURSERY_SIZE=16777216 %s < build/repl_input.scm > build/repl_tmp.s 2>build/repl_err.log", self_path);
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
                unlink("build/repl_input.scm");
                continue;
            }
            
            // Link to shared library
            char gcc_cmd[2048];
            snprintf(gcc_cmd, sizeof(gcc_cmd), "gcc -shared -fPIC -o build/repl_tmp.so build/repl_tmp.s 2>/dev/null");
            status = system(gcc_cmd);
            if (status != 0) {
                fprintf(stderr, "Error: Linker failed.\n");
                unlink("build/repl_input.scm");
                unlink("build/repl_tmp.s");
                continue;
            }
            
            // Execute shared library
            intptr_t res = scheme_execute_repl_so("build/repl_tmp.so");
            
            // Print result
            if (res != 79) { // 79 is #<void>
                print_value(res);
                printf("\n");
            }
            
            // Clean up temporary files
            unlink("build/repl_input.scm");
            unlink("build/repl_tmp.s");
            unlink("build/repl_tmp.so");
        }
        
        free(nursery_start);
        free(old_gen_space1);
        free(old_gen_space2);
        return 0;
    }
#endif
    
    intptr_t val = scheme_entry(nursery_start, nursery_end);
    if (val != 79) {
        print_value(val);
        printf("\n");
    }
    
    free(nursery_start);
    free(old_gen_space1);
    free(old_gen_space2);
    return 0;
}

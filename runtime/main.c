#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>

// Extern metadata and frame trackers
extern intptr_t scheme_entry(void* nursery_start, void* nursery_end);
extern uint64_t scheme_stackmaps[];
void* scheme_stack_bottom = NULL;

// Generational Heap structures
uint8_t* nursery_start = NULL;
uint8_t* nursery_end = NULL;
uint8_t* old_gen_start = NULL;
uint8_t* old_gen_end = NULL;
uint8_t* old_gen_free = NULL;

// Global register variables for garbage collection/allocation tracking
register uint8_t* r15 asm("r15");
register uint8_t* r14 asm("r14");

#include <string.h>

#define MAX_DYNAMIC_SYMBOLS 4096
char* dynamic_symbols[MAX_DYNAMIC_SYMBOLS];
int dynamic_symbols_count = 0;

intptr_t get_symbol(const char* name) {
    extern const char* symbol_names[];
    int static_count = 0;
    for (int i = 0; symbol_names[i] != NULL; i++) {
        if (strcmp(symbol_names[i], name) == 0) {
            return (intptr_t)((i << 8) | 0x1F);
        }
        static_count++;
    }
    for (int i = 0; i < dynamic_symbols_count; i++) {
        if (strcmp(dynamic_symbols[i], name) == 0) {
            return (intptr_t)(((static_count + i) << 8) | 0x1F);
        }
    }
    if (dynamic_symbols_count >= MAX_DYNAMIC_SYMBOLS) {
        fprintf(stderr, "Fatal: Dynamic symbol table overflow!\n");
        exit(1);
    }
    dynamic_symbols[dynamic_symbols_count] = strdup(name);
    intptr_t res = (intptr_t)(((static_count + dynamic_symbols_count) << 8) | 0x1F);
    dynamic_symbols_count++;
    return res;
}

intptr_t allocate_pair(intptr_t car, intptr_t cdr) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 24 > r14) {
        fprintf(stderr, "Fatal: Nursery overflow in C reader! Run with larger nursery.\n");
        exit(1);
    }
    *(uint64_t*)free_ptr = 128;
    *(intptr_t*)(free_ptr + 8) = car;
    *(intptr_t*)(free_ptr + 16) = cdr;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 24;
    return (intptr_t)res_payload | 1;
}

int next_char() {
    int c;
    while (1) {
        c = getchar();
        if (c == EOF) return EOF;
        if (c == ';') {
            while (1) {
                c = getchar();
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
    
    *(uint64_t*)free_ptr = (uint64_t)((aligned_len * 8) | 2);
    
    memset(free_ptr + 8, 0, aligned_len);
    strcpy((char*)(free_ptr + 8), str);
    
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + total_bytes;
    return (intptr_t)res_payload | 1;
}

intptr_t parse_datum() {
    int c = next_char();
    if (c == EOF) return 63;
    
    if (c == '"') {
        char str_buf[4096];
        int str_len = 0;
        while (1) {
            int next_c = getchar();
            if (next_c == EOF) {
                fprintf(stderr, "Parser Error: Unterminated string literal\n");
                exit(1);
            }
            if (next_c == '"') {
                break;
            }
            if (next_c == '\\') {
                int escape_c = getchar();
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
        int c2 = getchar();
        if (c2 == 't') return 111;
        if (c2 == 'f') return 47;
        fprintf(stderr, "Parser Error: Invalid immediate prefix #%c\n", c2);
        exit(1);
    }
    
    if (c == '(') {
        int c2 = next_char();
        if (c2 == ')') {
            return 19;
        }
        ungetc(c2, stdin);
        intptr_t head = 19;
        intptr_t tail = 19;
        intptr_t car_val = parse_datum();
        head = allocate_pair(car_val, 19);
        tail = head;
        while (1) {
            int c3 = next_char();
            if (c3 == ')') {
                break;
            }
            if (c3 == '.') {
                int next_c = getchar();
                if (next_c == ' ' || next_c == '\t' || next_c == '\n' || next_c == '\r') {
                    intptr_t cdr_val = parse_datum();
                    int closing = next_char();
                    if (closing != ')') {
                        fprintf(stderr, "Parser Error: Expected closing parenthesis after dotted tail, got '%c'\n", closing);
                        exit(1);
                    }
                    intptr_t* tail_pair = (intptr_t*)(tail - 1);
                    tail_pair[1] = cdr_val;
                    break;
                } else {
                    ungetc(next_c, stdin);
                    ungetc('.', stdin);
                }
            } else {
                ungetc(c3, stdin);
            }
            intptr_t next_val = parse_datum();
            intptr_t next_pair = allocate_pair(next_val, 19);
            intptr_t* tail_pair = (intptr_t*)(tail - 1);
            tail_pair[1] = next_pair;
            tail = next_pair;
        }
        return head;
    }
    
    if (c == '\'') {
        intptr_t quoted = parse_datum();
        intptr_t quote_sym = get_symbol("quote");
        return allocate_pair(quote_sym, allocate_pair(quoted, 19));
    }
    
    char buf[256];
    int len = 0;
    buf[len++] = c;
    while (1) {
        int next_c = getchar();
        if (next_c == EOF) break;
        if (next_c == ' ' || next_c == '\t' || next_c == '\n' || next_c == '\r' ||
            next_c == '(' || next_c == ')' || next_c == ';' || next_c == '\'') {
            ungetc(next_c, stdin);
            break;
        }
        if (len < 255) {
            buf[len++] = next_c;
        }
    }
    buf[len] = '\0';
    
    char* endptr;
    long val = strtol(buf, &endptr, 10);
    if (*endptr == '\0') {
        return (intptr_t)(val << 3);
    }
    return get_symbol(buf);
}

intptr_t scheme_read_datum() {
    return parse_datum();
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
    uint64_t header = ((uint64_t)payload_words * 8 * 8) | 2;
    str_obj[0] = header;
    char* dest = (char*)&str_obj[1];
    strcpy(dest, name);
    
    intptr_t res = (intptr_t)&str_obj[1] | 1;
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

void print_value(intptr_t val);

intptr_t scheme_string_equal(intptr_t s1, intptr_t s2) {
    if (s1 == s2) return 111; // #t
    if ((s1 & 7) != 1 || (s2 & 7) != 1) return 47; // #f
    uint64_t* h1 = (uint64_t*)((uint8_t*)(s1 - 1) - 8);
    uint64_t* h2 = (uint64_t*)((uint8_t*)(s2 - 1) - 8);
    if ((*h1 & 7) != 2 || (*h2 & 7) != 2) return 47; // not strings
    if (*h1 != *h2) return 47; // different lengths/types
    uint64_t len = *h1 >> 3;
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
    } else if ((val & 0x7) == 0) {
        printf("%ld", val >> 3);
    } else if ((val & 0x7) == 1) {
        uint64_t header = *(uint64_t*)((uint8_t*)(val - 1) - 8);
        uint64_t type = header & 7;
        if (type == 0) {
            intptr_t* pair = (intptr_t*)(val - 1);
            printf("(");
            print_value(pair[0]);
            printf(" . ");
            print_value(pair[1]);
            printf(")");
        } else if (type == 2) {
            printf("%s", (char*)(val - 1));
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

uint64_t get_stackmap_active_slots(void* ret_addr) {
    uint64_t map_count = scheme_stackmaps[0];
    for (uint64_t i = 0; i < map_count; i++) {
        void* addr = (void*)scheme_stackmaps[1 + 2*i];
        if (addr == ret_addr) {
            return scheme_stackmaps[1 + 2*i + 1];
        }
    }
    return (uint64_t)-1; // Not found
}

void scheme_trigger_stackmap_dump() {
    void* rbp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    
    printf("--- Stackmap Dump Start ---\n");
    
    void** callee_frame = (void**)rbp_val;
    void** curr = (void**)callee_frame[0]; // Scheme frame
    
    while (curr != NULL) {
        void* ret_addr = callee_frame[1];
        uint64_t active_slots = get_stackmap_active_slots(ret_addr);
        
        if (active_slots != (uint64_t)-1) {
            printf("Frame Safe Point RetAddr: %p\n", ret_addr);
            printf("Active Stack Slots Count: %ld\n", active_slots);
            
            for (uint64_t j = 0; j < active_slots; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if ((val & 7) == 1) {
                    printf("  Slot [-%ld] ROOT Pointer: ", j + 1);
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

// Minor GC: Cheney copying collector
int is_in_nursery(void* ptr) {
    return (uint8_t*)ptr >= nursery_start && (uint8_t*)ptr < nursery_end;
}

int is_heap_ptr(intptr_t val) {
    return (val & 7) == 1;
}

intptr_t forward(intptr_t val) {
    if (!is_heap_ptr(val)) return val;
    
    void* old_ptr = (void*)(val - 1);
    if (!is_in_nursery(old_ptr)) return val;
    
    intptr_t* old_obj = (intptr_t*)old_ptr;
    
    // Self-describing forwarding pointers check
    intptr_t first_word = old_obj[0];
    if (is_heap_ptr(first_word)) {
        void* target_ptr = (void*)(first_word - 1);
        if ((uint8_t*)target_ptr >= old_gen_start && (uint8_t*)target_ptr < old_gen_free) {
            return first_word;
        }
    }
    
    // Retrieve size from header (located 8 bytes before old_ptr)
    uint64_t* old_hdr_ptr = (uint64_t*)((uint8_t*)old_ptr - 8);
    uint64_t header = *old_hdr_ptr;
    uint64_t payload_size = header >> 3;
    
    // Copy header + payload to Old Gen
    uint8_t* target_addr = old_gen_free;
    for (uint64_t i = 0; i < payload_size + 8; i++) {
        target_addr[i] = ((uint8_t*)old_hdr_ptr)[i];
    }
    old_gen_free += (payload_size + 8);
    
    // New payload pointer
    intptr_t new_val = ((intptr_t)(target_addr + 8)) | 1;
    
    // Leave forwarding pointer in payload slot 0
    old_obj[0] = new_val;
    
    return new_val;
}

void scheme_collect_garbage() {
    void* rbp_val;
    asm("movq %%rbp, %0" : "=r"(rbp_val));
    
    uint8_t* scan = old_gen_free;
    
    // 1. Walk stack and forward direct root heap pointers
    void** callee_frame = (void**)rbp_val;
    void** curr = (void**)callee_frame[0]; // Scheme frame
    
    while (curr != NULL) {
        void* ret_addr = callee_frame[1];
        uint64_t active_slots = get_stackmap_active_slots(ret_addr);
        
        if (active_slots != (uint64_t)-1) {
            for (uint64_t j = 0; j < active_slots; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    *slot_ptr = forward(val);
                }
            }
        }
        
        if (curr == scheme_stack_bottom) {
            break;
        }
        callee_frame = curr;
        curr = (void**)curr[0];
    }
    
    // 2. Scan Old Gen to forward reachable child elements
    while (scan < old_gen_free) {
        uint64_t header = *(uint64_t*)scan;
        uint64_t payload_size = header >> 3;
        uint64_t type = header & 7;
        
        intptr_t* payload = (intptr_t*)(scan + 8);
        
        if (type == 0) {
            // Pair
            payload[0] = forward(payload[0]);
            payload[1] = forward(payload[1]);
        } else if (type == 1) {
            // Closure: skip slot 0, forward captured vars
            uint64_t captured_count = (payload_size / 8) - 1;
            for (uint64_t i = 0; i < captured_count; i++) {
                payload[1 + i] = forward(payload[1 + i]);
            }
        }
        
        scan += (payload_size + 8);
    }
    
    // 3. Reset nursery allocation registers in CPU context
    asm("movq %0, %%r15" : : "r"(nursery_start));
    asm("movq %0, %%r14" : : "r"(nursery_end));
}

int main() {
    uint64_t nursery_size = 256; // Default 256 for stress testing
    char* env_size = getenv("SCHEME16_NURSERY_SIZE");
    if (env_size) {
        nursery_size = strtoull(env_size, NULL, 10);
    }
    
    nursery_start = malloc(nursery_size);
    nursery_end = nursery_start + nursery_size;
    
    // Allocate 1MB Old Generation space
    old_gen_start = malloc(1024 * 1024);
    old_gen_end = old_gen_start + 1024 * 1024;
    old_gen_free = old_gen_start;
    
    if (!nursery_start || !old_gen_start) {
        fprintf(stderr, "Runtime Error: Failed to allocate heap.\n");
        return 1;
    }
    
    intptr_t val = scheme_entry(nursery_start, nursery_end);
    if (val != 79) {
        print_value(val);
        printf("\n");
    }
    
    free(nursery_start);
    free(old_gen_start);
    return 0;
}

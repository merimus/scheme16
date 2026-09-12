#include "runtime.h"
#include "gc.h"
#include "stackmap.h"
#include "validator.h"
#include "primitives.h"
#include "threads.h"

// Generational Heap structures
__thread uint8_t* nursery_start = NULL;
__thread uint8_t* nursery_end = NULL;
__thread uint8_t* nursery_end_effective = NULL;

uint8_t* old_gen_space1 = NULL;
uint8_t* old_gen_space2 = NULL;
uint64_t old_gen_size = 0;
uint64_t old_gen_max_size = 8ULL * 1024 * 1024 * 1024; // 8GB default max

uint8_t* old_gen_active_start = NULL;
uint8_t* old_gen_active_free = NULL;
uint8_t* old_gen_active_end = NULL;

uint8_t* old_gen_inactive_start = NULL;
uint8_t* old_gen_inactive_end = NULL;

// Remembered set
__thread intptr_t** remembered_set = NULL;
__thread intptr_t remembered_set_count = 0;
__thread intptr_t remembered_set_capacity = 1048576; // 1M entries default

int gc_verbose = -1;
int gc_validate = -1;
int gc_poison = -1;
int gc_in_major_cycle = 0;
int consecutive_high_old_gen_majors = 0;
volatile int old_gen_resize_pending = 0;
uint64_t gc_cycle_count = 0;
volatile int gc_debug = -1;

void scheme_remembered_set_overflow(intptr_t* slot) {
    intptr_t new_cap = remembered_set_capacity * 2;
    if (new_cap < 1048576) new_cap = 1048576;
    intptr_t** new_set = (intptr_t**)realloc(remembered_set, new_cap * sizeof(intptr_t*));
    if (!new_set) {
        fprintf(stderr, "Fatal: Out of memory growing remembered set to %ld entries\n", (long)new_cap);
        exit(1);
    }
    remembered_set = new_set;
    remembered_set_capacity = new_cap;
    thread_t* self = current_thread_descriptor;
    if (self) {
        self->remembered_set_base = remembered_set;
    }
    remembered_set[remembered_set_count++] = slot;
}

int is_in_nursery(void* ptr) REQUIRES(thread_table_mutex) {
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->nursery_start && (uint8_t*)ptr >= t->nursery_start && (uint8_t*)ptr < t->nursery_end) {
            return 1;
        }
    }
    return 0;
}

int should_forward(void* ptr) REQUIRES(thread_table_mutex) {
    if (is_in_nursery(ptr)) {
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

int is_char(intptr_t val) {
    return (val & CHAR_MASK) == CHAR_TAG;
}

uint64_t get_object_alloc_size(uint64_t type, uint64_t payload_size) {
    if (type == TYPE_BYTEVECTOR || type == TYPE_BIGNUM) {
        return (payload_size + 7) & ~7;
    }
    if (type == TYPE_STRING) {
        return ((payload_size + 1) + 7) & ~7;
    }
    return (payload_size + 7) & ~7;
}

intptr_t forward(intptr_t val) REQUIRES(thread_table_mutex) {
    if (!is_heap_ptr(val)) return val;
    validate_heap_pointer(val, "forwarding val", NULL);
    
    void* old_ptr = UNTAG_HEAP_PTR(val);
    if (!should_forward(old_ptr)) return val;
    
    uint64_t* old_hdr_ptr = PAYLOAD_TO_HEADER_PTR(old_ptr);
    uint64_t header = *old_hdr_ptr;
    if (header & (1ULL << 63)) {
        return (intptr_t)(header & ~(1ULL << 63));
    }
    
    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    uint64_t type = header & HEAP_TYPE_MASK;
    uint64_t alloc_size = get_object_alloc_size(type, payload_size);
    
    uint64_t total_object_size = alloc_size + 8;
    if (old_gen_active_free + total_object_size > old_gen_active_end) {
        fprintf(stderr, "Fatal Error: Out of memory (Old Gen space exhausted). Free=%p, End=%p, SizeNeeded=%ld\n",
                old_gen_active_free, old_gen_active_end, (long)total_object_size);
        exit(1);
    }
    
    // Track promoted bytes per thread nursery
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start &&
            (uint8_t*)old_ptr >= t->nursery_start && (uint8_t*)old_ptr < t->nursery_end) {
            t->bytes_promoted_this_cycle += total_object_size;
            break;
        }
    }
    
    // Copy header + payload (up to alloc_size) to Old Gen
    uint8_t* target_addr = old_gen_active_free;
    if (__builtin_expect(total_object_size == 24, 1)) {
        uint64_t* dst64 = (uint64_t*)target_addr;
        dst64[0] = old_hdr_ptr[0];
        dst64[1] = old_hdr_ptr[1];
        dst64[2] = old_hdr_ptr[2];
    } else {
        memcpy(target_addr, old_hdr_ptr, total_object_size);
    }
    old_gen_active_free += total_object_size;

    // New payload pointer
    intptr_t new_val = TAG_HEAP_PTR(target_addr + 8);

    // Leave forwarding pointer in header word with bit 63 set
    *old_hdr_ptr = ((uint64_t)new_val) | (1ULL << 63);

    return new_val;
}

void scheme_push_exception_handler(intptr_t handler) {
    thread_t* self = current_thread_descriptor;
    self->exception_handler = allocate_pair(handler, self->exception_handler);
}

void scheme_pop_exception_handler(void) {
    thread_t* self = current_thread_descriptor;
    if (self->exception_handler != SCHEME_FALSE_VAL) { // not #f
        intptr_t* payload = (intptr_t*)UNTAG_HEAP_PTR(self->exception_handler);
        self->exception_handler = payload[1]; // cdr
    }
}

intptr_t scheme_get_current_handler(void) {
    thread_t* self = current_thread_descriptor;
    if (self->exception_handler == SCHEME_FALSE_VAL) return SCHEME_FALSE_VAL; // #f
    intptr_t* payload = (intptr_t*)UNTAG_HEAP_PTR(self->exception_handler);
    return payload[0]; // car
}

intptr_t scheme_get_active_winds(void) {
    thread_t* self = current_thread_descriptor;
    return self->active_wind_handlers;
}

void scheme_set_active_winds(intptr_t winds) {
    thread_t* self = current_thread_descriptor;
    self->active_wind_handlers = winds;
}

intptr_t scheme_capture_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid) {
    uint8_t* free_ptr = r15;
    thread_t* self = current_thread_descriptor;
    
    intptr_t stack_bytes = (uint8_t*)scheme_stack_bottom - (uint8_t*)scheme_rsp;
    if (stack_bytes < 0) {
        fprintf(stderr, "Fatal Error: Stack underflow/corruption in continuation capture!\n");
        exit(1);
    }
    stack_bytes = (stack_bytes + 7) & ~7;
    
    int stack_words = stack_bytes / 8;
    int payload_words = CONTINUATION_METADATA_WORDS + stack_words;
    int total_bytes = (payload_words + 1) * 8;
    
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_bytes > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in continuation capture even after GC!\n");
            exit(1);
        }
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(payload_words * sizeof(intptr_t), TYPE_CONTINUATION, asid);
    
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    payload[CONTINUATION_SLOT_RBP] = (intptr_t)scheme_rbp;
    payload[CONTINUATION_SLOT_RSP] = (intptr_t)scheme_rsp;
    payload[CONTINUATION_SLOT_STACK_BYTES] = (intptr_t)stack_bytes;
    payload[CONTINUATION_SLOT_RET_ADDR] = ret_addr;
    payload[CONTINUATION_SLOT_STACK_BOTTOM] = (intptr_t)scheme_stack_bottom;
    
    payload[CONTINUATION_SLOT_SAVED_RBX] = self->saved_rbx;
    payload[CONTINUATION_SLOT_SAVED_R12] = self->saved_r12;
    payload[CONTINUATION_SLOT_SAVED_R13] = self->saved_r13;
    
    payload[CONTINUATION_SLOT_EX_HANDLER] = self->exception_handler;
    
    memcpy(&payload[CONTINUATION_SLOT_STACK_DATA], scheme_rsp, stack_bytes);
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

intptr_t scheme_capture_downward_continuation(intptr_t* scheme_rbp, intptr_t* scheme_rsp, intptr_t ret_addr, uint64_t asid) {
    uint8_t* free_ptr = r15;
    thread_t* self = current_thread_descriptor;
    int payload_words = DOWNWARD_CONTINUATION_WORDS;
    int total_bytes = (payload_words + 1) * 8;
    
    if (free_ptr + total_bytes > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_bytes > r14) {
            fprintf(stderr, "Fatal: Nursery overflow in downward continuation capture!\n");
            exit(1);
        }
    }
    
    *(uint64_t*)free_ptr = MAKE_HEADER(payload_words * sizeof(intptr_t), TYPE_DOWNWARD_CONTINUATION, asid);
    
    intptr_t* payload = (intptr_t*)(free_ptr + 8);
    payload[DOWNWARD_CONT_SLOT_RBP] = (intptr_t)scheme_rbp;
    payload[DOWNWARD_CONT_SLOT_RSP] = (intptr_t)scheme_rsp;
    payload[DOWNWARD_CONT_SLOT_RET_ADDR] = ret_addr;
    payload[DOWNWARD_CONT_SLOT_STACK_BOTTOM] = (intptr_t)scheme_stack_bottom;
    payload[DOWNWARD_CONT_SLOT_EX_HANDLER] = self->exception_handler;
    payload[DOWNWARD_CONT_SLOT_SAVED_RBX] = self->saved_rbx;
    payload[DOWNWARD_CONT_SLOT_SAVED_R12] = self->saved_r12;
    payload[DOWNWARD_CONT_SLOT_SAVED_R13] = self->saved_r13;
    
    r15 = free_ptr + total_bytes;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

void scheme_restore_continuation(intptr_t cont_obj, intptr_t val) {
    uint64_t header = GET_OBJECT_HEADER(cont_obj);
    uint64_t type = header & HEAP_TYPE_MASK;
    intptr_t* payload = (intptr_t*)UNTAG_HEAP_PTR(cont_obj);
    intptr_t* scheme_rbp = (intptr_t*)payload[CONTINUATION_SLOT_RBP];
    intptr_t* scheme_rsp = (intptr_t*)payload[CONTINUATION_SLOT_RSP];
    thread_t* self = current_thread_descriptor;

    if (type == TYPE_DOWNWARD_CONTINUATION) {
        intptr_t ret_addr = payload[DOWNWARD_CONT_SLOT_RET_ADDR];
        void* current_rbp;
        asm volatile("movq %%rbp, %0" : "=r"(current_rbp));
        
        if (scheme_rsp == NULL || (uintptr_t)current_rbp > (uintptr_t)scheme_rbp) {
            fprintf(stderr, "Fatal Error: Downward continuation escaped dynamic extent!\n");
            exit(1);
        }
        
        self->exception_handler = payload[DOWNWARD_CONT_SLOT_EX_HANDLER];
        in_c_runtime = 0;

        register intptr_t* r_rsp asm("r8") = scheme_rsp;
        register intptr_t* r_rbp asm("r9") = scheme_rbp;
        register intptr_t r_val asm("rax") = val;
        register intptr_t r_ret asm("rdx") = ret_addr;
        register intptr_t r_rbx asm("rbx") = payload[DOWNWARD_CONT_SLOT_SAVED_RBX];
        register intptr_t r_r12 asm("r12") = payload[DOWNWARD_CONT_SLOT_SAVED_R12];
        register intptr_t r_r13 asm("r13") = payload[DOWNWARD_CONT_SLOT_SAVED_R13];
        asm volatile (
            "movq %0, %%rsp\n\t"
            "movq %1, %%rbp\n\t"
            "jmp *%3\n\t"
            :
            : "r"(r_rsp), "r"(r_rbp), "r"(r_val), "r"(r_ret), "r"(r_rbx), "r"(r_r12), "r"(r_r13)
            : "memory"
        );
    } else {
        intptr_t stack_bytes = payload[CONTINUATION_SLOT_STACK_BYTES];
        intptr_t ret_addr = payload[CONTINUATION_SLOT_RET_ADDR];
        
        self->exception_handler = payload[CONTINUATION_SLOT_EX_HANDLER];
        in_c_runtime = 0;
        
        void* stack_src = &payload[CONTINUATION_SLOT_STACK_DATA];
        intptr_t stack_words = stack_bytes >> 3;
        register void* r_src asm("rsi") = stack_src;
        register void* r_dst asm("rdi") = scheme_rsp;
        register intptr_t r_words asm("rcx") = stack_words;
        register intptr_t* r_rsp asm("r8") = scheme_rsp;
        register intptr_t* r_rbp asm("r9") = scheme_rbp;
        register intptr_t r_val asm("rax") = val;
        register intptr_t r_ret asm("rdx") = ret_addr;
        register intptr_t r_rbx asm("rbx") = payload[CONTINUATION_SLOT_SAVED_RBX];
        register intptr_t r_r12 asm("r12") = payload[CONTINUATION_SLOT_SAVED_R12];
        register intptr_t r_r13 asm("r13") = payload[CONTINUATION_SLOT_SAVED_R13];
        asm volatile (
            "movq %3, %%rsp\n\t"
            "cld\n\t"
            "rep movsq\n\t"
            "movq %3, %%rsp\n\t"
            "movq %4, %%rbp\n\t"
            "jmp *%6\n\t"
            :
            : "r"(r_src), "r"(r_dst), "r"(r_words), "r"(r_rsp), "r"(r_rbp), "r"(r_val), "r"(r_ret), "r"(r_rbx), "r"(r_r12), "r"(r_r13)
            : "memory"
        );
    }
}

intptr_t safe_call_scheme_entry(intptr_t (*entry)(void*, void*), void* nursery_start, void* nursery_end) {
    intptr_t res;
    asm volatile (
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%rbx, 192(%%r11)\n\t"
        "movq %%r12, 200(%%r11)\n\t"
        "movq %%r13, 208(%%r11)\n\t"
        "xorq %%rbx, %%rbx\n\t"
        "xorq %%r12, %%r12\n\t"
        "xorq %%r13, %%r13\n\t"
        "call *%3\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%r15, 176(%%r11)\n\t"
        "movq 192(%%r11), %%rbx\n\t"
        "movq 200(%%r11), %%r12\n\t"
        "movq 208(%%r11), %%r13\n\t"
        : "=a"(res), "+D"(nursery_start), "+S"(nursery_end)
        : "r"(entry)
        : "rcx", "rdx", "r8", "r9", "r10", "r11", "r14", "r15"
    );
    return res;
}

intptr_t call_scheme_procedure(intptr_t proc_val) {
    intptr_t* closure = (intptr_t*)UNTAG_HEAP_PTR(proc_val);
    void* entry_label = (void*)closure[0];
    
    register intptr_t r10_val asm("r10") = proc_val;
    register void* rdx_val asm("rdx") = entry_label;
    register intptr_t rax_val asm("rax") = 0;
    
    intptr_t res;
    asm volatile (
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%rbx, 192(%%r11)\n\t"
        "movq %%r12, 200(%%r11)\n\t"
        "movq %%r13, 208(%%r11)\n\t"
        "movq 176(%%r11), %%r15\n\t"
        "movq 184(%%r11), %%r14\n\t"
        "xorq %%rbx, %%rbx\n\t"
        "xorq %%r12, %%r12\n\t"
        "xorq %%r13, %%r13\n\t"
        "call *%2\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r11\n\t"
        "movq %%fs:(%%r11), %%r11\n\t"
        "movq %%r15, 176(%%r11)\n\t"
        "movq 192(%%r11), %%rbx\n\t"
        "movq 200(%%r11), %%r12\n\t"
        "movq 208(%%r11), %%r13\n\t"
        : "=a"(res), "+r"(r10_val), "+r"(rdx_val)
        : "r"(rax_val)
        : "rcx", "rsi", "rdi", "r8", "r9", "r11", "r14", "r15"
    );
    return res;
}

void trace_stack_for_thread(thread_t* t, void* rbp_val) REQUIRES(thread_table_mutex) {
    void* fake_frame[2];
    void** callee_frame;
    if (t->blocking_c_call_return_address) {
        fake_frame[0] = t->last_scheme_rbp;
        fake_frame[1] = t->blocking_c_call_return_address;
        callee_frame = fake_frame;
    } else {
        callee_frame = (void**)rbp_val;
    }
    if (callee_frame == NULL) return;
    void** curr = (void**)callee_frame[0];
    
    while (curr != NULL) {
        if (((uintptr_t)curr & 7) != 0 || (uintptr_t)curr < 0x1000) {
            break;
        }
        if (curr == (void**)t->stack_bottom) {
            break;
        }
        void* saved_rbp = curr[0];
        if (gc_verbose == 1) {
            fprintf(stderr, "[GC Stack Walk Debug] curr=%p, saved_rbp=%p, ret_addr=%p\n", curr, saved_rbp, callee_frame[1]);
            fflush(stderr);
        }
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);
        
        if (sm != NULL) {
            if (gc_verbose == 1) {
                fprintf(stderr, "[GC Trace Thread %p] Frame RBP: %p, RetAddr: %p, LocalSlots: %ld, FrameSize: %ld, ArgSlots: %ld\n",
                       (void*)t->sys_thread, curr, ret_addr, (long)sm->local_count, (long)sm->frame_size_in_words, (long)sm->arg_count);
                fflush(stderr);
            }
            for (uint64_t j = 0; j < sm->local_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack local slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    validate_heap_pointer(val, "stack arg slot during GC", slot_ptr);
                    *slot_ptr = forward(val);
                }
            }
        }
        
        if (saved_rbp == t->stack_bottom || saved_rbp == NULL) {
            break;
        }
        if (((uintptr_t)saved_rbp & 7) != 0 || (uintptr_t)saved_rbp < 0x1000) {
            break;
        }
        callee_frame = curr;
        curr = (void**)saved_rbp;
    }
}

static void format_bytes(char* buf, size_t buf_size, uint64_t bytes) {
    if (bytes >= 1024 * 1024) {
        if (bytes % (1024 * 1024) == 0) {
            snprintf(buf, buf_size, "%luMB", bytes / (1024 * 1024));
        } else {
            snprintf(buf, buf_size, "%.2fMB", (double)bytes / (1024 * 1024));
        }
    } else if (bytes >= 1024) {
        if (bytes % 1024 == 0) {
            snprintf(buf, buf_size, "%luKB", bytes / 1024);
        } else {
            snprintf(buf, buf_size, "%.2fKB", (double)bytes / 1024);
        }
    } else {
        snprintf(buf, buf_size, "%luB", bytes);
    }
}

void refresh_nursery_registers(thread_t* self) {
    if (!self) return;
    nursery_start = self->nursery_start;
    nursery_end = self->nursery_end;
    uint64_t safety_margin = (nursery_end - nursery_start) / 8;
    if (safety_margin > 8 * 1024 * 1024) {
        safety_margin = 8 * 1024 * 1024;
    }
    nursery_end_effective = nursery_end - safety_margin;
    self->nursery_end_effective = nursery_end_effective;
}

void scheme_collect_garbage_internal() {
    uint8_t* initial_old_gen_active_free = old_gen_active_free;
    gc_cycle_count++;
    if (gc_verbose == -1) {
        gc_verbose = getenv("SCHEME16_GC_VERBOSE") ? 1 : 0;
    }
    if (gc_poison == -1) {
        gc_poison = getenv("SCHEME16_GC_POISON") ? 1 : 0;
    }
    if (gc_debug == -1) {
        gc_debug = getenv("SCHEME16_GC_DEBUG") ? 1 : 0;
    }
    if (gc_verbose == 1) {
        fprintf(stderr, "[GC] Collection cycle started (Major=%d). Active Old Gen Free/End: %p/%p\n",
                gc_in_major_cycle, old_gen_active_free, old_gen_active_end);
    }

    suspend_all_threads();

    for (int i = 0; i < active_thread_count; i++) {
        if (active_threads[i]) {
            active_threads[i]->bytes_promoted_this_cycle = 0;
        }
    }

    if (gc_verbose == 1) {
        fprintf(stderr, "[GC Thread Table] active_thread_count=%d\n", active_thread_count);
        for (int i = 0; i < active_thread_count; i++) {
            thread_t* t = active_threads[i];
            fprintf(stderr, "  Thread %p: sys_thread=%lx, state=%d, initialized=%d, saved_rbp=%p, last_scheme_rbp=%p\n",
                    t, (unsigned long)t->sys_thread, t->state, t->initialized, t->saved_rbp, t->last_scheme_rbp);
        }
    }

    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (is_heap_ptr(t->exception_handler)) {
            validate_heap_pointer(t->exception_handler, "thread exception handler during GC", &t->exception_handler);
            t->exception_handler = forward(t->exception_handler);
        }
        if (is_heap_ptr(t->active_wind_handlers)) {
            validate_heap_pointer(t->active_wind_handlers, "thread active wind handlers during GC", &t->active_wind_handlers);
            t->active_wind_handlers = forward(t->active_wind_handlers);
        }
        if (is_heap_ptr(t->thunk)) {
            validate_heap_pointer(t->thunk, "thread thunk root during GC", &t->thunk);
            t->thunk = forward(t->thunk);
        }
        if (is_heap_ptr(t->result)) {
            validate_heap_pointer(t->result, "thread result root during GC", &t->result);
            t->result = forward(t->result);
        }
        if (t->saved_context) {
            greg_t* gregs = t->saved_context->uc_mcontext.gregs;
            int reg_indices[] = {
                REG_RAX, REG_RBX, REG_RCX, REG_RDX, REG_RSI, REG_RDI,
                REG_RBP, REG_RSP, REG_R8, REG_R9, REG_R10, REG_R11,
                REG_R12, REG_R13, REG_R14, REG_R15
            };
            for (int r = 0; r < 16; r++) {
                int idx = reg_indices[r];
                intptr_t val = (intptr_t)gregs[idx];
                if (is_valid_heap_ptr(val)) {
                    validate_heap_pointer(val, "register root during GC", (void*)&gregs[idx]);
                    gregs[idx] = (greg_t)forward(val);
                }
            }
        }
        // Do not scan t->saved_rbx/r12/r13 as heap roots:
        // register-allocated variables never span calls or safepoints (they are spilled
        // to stack slots with precise stackmaps), and stale pointers in saved registers
        // cause false root promotion and memory corruption.

        if (t->stack_bottom == NULL) {
            continue;
        }
        if (t->active_syscall_buffer_ptr && *(t->active_syscall_buffer_ptr)) {
            intptr_t* root_ptr = *(t->active_syscall_buffer_ptr);
            intptr_t val = *root_ptr;
            if (is_heap_ptr(val)) {
                validate_heap_pointer(val, "active syscall buffer root during GC", root_ptr);
                *root_ptr = forward(val);
            }
        }
        void* rbp_val;
        if (t == current_thread_descriptor) {
            asm("movq %%rbp, %0" : "=r"(rbp_val));
        } else if (t->last_scheme_rbp) {
            rbp_val = t->last_scheme_rbp;
        } else {
            rbp_val = t->saved_rbp;
        }
        trace_stack_for_thread(t, rbp_val);
    }

    extern intptr_t* scheme_global_roots[];
    intptr_t global_roots_count = (intptr_t)scheme_global_roots[0];
    for (intptr_t i = 1; i <= global_roots_count; i++) {
        intptr_t* root_ptr = scheme_global_roots[i];
        intptr_t val = *root_ptr;
        if (is_heap_ptr(val)) {
            validate_heap_pointer(val, "global variable root during GC", root_ptr);
            *root_ptr = forward(val);
        }
    }

    if (!gc_in_major_cycle) {
        for (int t_idx = 0; t_idx < active_thread_count; t_idx++) {
            thread_t* t = active_threads[t_idx];
            if (t->remembered_set_ptr && t->remembered_set_count_ptr) {
                intptr_t** rem_set = *(t->remembered_set_ptr);
                intptr_t rem_count = *(t->remembered_set_count_ptr);
                for (intptr_t i = 0; i < rem_count; i++) {
                    intptr_t* slot_ptr = rem_set[i];
                    intptr_t val = *slot_ptr;
                    if (is_heap_ptr(val) && is_in_nursery((void*)(val - HEAP_PTR_TAG))) {
                        validate_heap_pointer(val, "remembered set slot during GC", slot_ptr);
                        *slot_ptr = forward(val);
                    }
                }
                *(t->remembered_set_count_ptr) = 0;
            }
        }
    }
    
    uint8_t* scan = gc_in_major_cycle ? old_gen_active_start : initial_old_gen_active_free;
    while (scan < old_gen_active_free) {
        uint64_t header = *(uint64_t*)scan;
        uint64_t payload_size = GET_PAYLOAD_SIZE(header);
        uint64_t type = header & HEAP_TYPE_MASK;
        
        intptr_t* payload = (intptr_t*)(scan + 8);
        
        if (type == TYPE_PAIR || type == TYPE_RATIONAL || type == TYPE_COMPLEX) {
            if (is_heap_ptr(payload[0])) {
                validate_heap_pointer(payload[0], "pair/rational/complex slot 0 during heap scan", &payload[0]);
                payload[0] = forward(payload[0]);
            }
            if (is_heap_ptr(payload[1])) {
                validate_heap_pointer(payload[1], "pair/rational/complex slot 1 during heap scan", &payload[1]);
                payload[1] = forward(payload[1]);
            }
        } else if (type == TYPE_MUTEX || type == TYPE_CONDVAR) {
            void* native_ptr = *(void**)payload;
            if (native_ptr) {
                mark_native_handle_live(native_ptr);
            }
        } else if (type == TYPE_CLOSURE) {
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
            if (is_heap_ptr(payload[CONTINUATION_SLOT_EX_HANDLER])) {
                validate_heap_pointer(payload[CONTINUATION_SLOT_EX_HANDLER], "continuation handler during GC", &payload[CONTINUATION_SLOT_EX_HANDLER]);
                payload[CONTINUATION_SLOT_EX_HANDLER] = forward(payload[CONTINUATION_SLOT_EX_HANDLER]);
            }
            intptr_t* scheme_rbp = (intptr_t*)payload[CONTINUATION_SLOT_RBP];
            intptr_t* scheme_rsp = (intptr_t*)payload[CONTINUATION_SLOT_RSP];
            
            uint8_t* stack_buf = (uint8_t*)&payload[CONTINUATION_SLOT_STACK_DATA];
            intptr_t stack_offset = stack_buf - (uint8_t*)scheme_rsp;
            void* cont_stack_bottom = (void*)payload[CONTINUATION_SLOT_STACK_BOTTOM];
            
            void** w_curr = (void**)scheme_rbp;
            void* curr_ret_addr = (void*)payload[CONTINUATION_SLOT_RET_ADDR];
            void** callee_copied __attribute__((unused)) = NULL;
            
            while (w_curr != NULL) {
                void** curr_copied = (void**)((uint8_t*)w_curr + stack_offset);
                if (w_curr == (void**)cont_stack_bottom) {
                    break;
                }
                void* next_ret_addr = curr_copied[1];
                
                stackmap_entry_t* sm = get_stackmap_entry(curr_ret_addr);
                if (sm != NULL) {
                    for (uint64_t j = 0; j < sm->local_count; j++) {
                        intptr_t* slot_ptr = (intptr_t*)curr_copied - 1 - j;
                        intptr_t val = *slot_ptr;
                        if (is_heap_ptr(val)) {
                            validate_heap_pointer(val, "continuation stack local during heap scan", slot_ptr);
                            *slot_ptr = forward(val);
                        }
                    }
                    for (uint64_t j = 0; j < sm->arg_count; j++) {
                        intptr_t* slot_ptr = (intptr_t*)curr_copied - sm->frame_size_in_words - 1 - j;
                        intptr_t val = *slot_ptr;
                        if (is_heap_ptr(val)) {
                            validate_heap_pointer(val, "continuation stack arg during heap scan", slot_ptr);
                            *slot_ptr = forward(val);
                        }
                    }
                }
                
                callee_copied = curr_copied;
                curr_ret_addr = next_ret_addr;
                w_curr = (void**)curr_copied[0];
            }
        } else if (type == TYPE_DOWNWARD_CONTINUATION) {
            if (is_heap_ptr(payload[DOWNWARD_CONT_SLOT_EX_HANDLER])) {
                validate_heap_pointer(payload[DOWNWARD_CONT_SLOT_EX_HANDLER], "downward continuation exception handler during GC", &payload[DOWNWARD_CONT_SLOT_EX_HANDLER]);
                payload[DOWNWARD_CONT_SLOT_EX_HANDLER] = forward(payload[DOWNWARD_CONT_SLOT_EX_HANDLER]);
            }
        } else if (type == TYPE_VECTOR) {
            uint64_t element_count = payload_size / 8;
            for (uint64_t i = 0; i < element_count; i++) {
                if (is_heap_ptr(payload[i])) {
                    validate_heap_pointer(payload[i], "vector element during heap scan", &payload[i]);
                    payload[i] = forward(payload[i]);
                }
            }
        } else if (type == TYPE_PORT) {
            if (is_heap_ptr(payload[1])) {
                validate_heap_pointer(payload[1], "port filename during heap scan", &payload[1]);
                payload[1] = forward(payload[1]);
            }
        } else if (type == TYPE_THREAD) {
            if (is_heap_ptr(payload[1])) {
                validate_heap_pointer(payload[1], "thread thunk during heap scan", &payload[1]);
                payload[1] = forward(payload[1]);
            }
        }

        uint64_t skip_size = get_object_alloc_size(type, payload_size);
        scan += (skip_size + 8);
    }
    
    remembered_set_count = 0;

    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start) {
            if (gc_poison == 1) {
                memset(t->nursery_start, 0x55, t->nursery_end - t->nursery_start);
            }
            t->nursery_free = t->nursery_start;
        }
    }

    if (!gc_in_major_cycle) {
        for (int i = 0; i < active_thread_count; i++) {
            thread_t* t = active_threads[i];
            if (t && t->initialized && t->nursery_start) {
                uint64_t nursery_sz = t->nursery_end - t->nursery_start;
                double percent_moved = nursery_sz > 0 ? ((double)t->bytes_promoted_this_cycle / nursery_sz) * 100.0 : 0.0;
                
                if (gc_verbose == 1) {
                    char nursery_str[32];
                    format_bytes(nursery_str, sizeof(nursery_str), nursery_sz);
                    fprintf(stderr, "[GC] Thread %p: %.0f%% of %s moved to old gen\n", t, percent_moved, nursery_str);
                }
                
                uint64_t max_allowed_nursery = 64ULL * 1024 * 1024;
                if (old_gen_size / 8 < max_allowed_nursery) {
                    max_allowed_nursery = old_gen_size / 8;
                }
                if (percent_moved > 30.0 && nursery_sz * 2 <= max_allowed_nursery) {
                    t->consecutive_high_promotions++;
                    if (t->consecutive_high_promotions >= 2) {
                        uint64_t new_nursery_size = nursery_sz * 2;
                        uint8_t* new_ptr = malloc(new_nursery_size);
                        if (new_ptr) {
                            free(t->nursery_start);
                            t->nursery_start = new_ptr;
                            t->nursery_end = new_ptr + new_nursery_size;
                            t->nursery_free = new_ptr;
                            if (t == &main_thread) {
                                nursery_start = new_ptr;
                                nursery_end = t->nursery_end;
                                uint64_t margin = new_nursery_size / 8;
                                if (margin > 8 * 1024 * 1024) margin = 8 * 1024 * 1024;
                                nursery_end_effective = t->nursery_end - margin;
                                t->nursery_end_effective = nursery_end_effective;
                            }
                            
                            char sz_str[32];
                            format_bytes(sz_str, sizeof(sz_str), new_nursery_size);
                            fprintf(stderr, "[GC] Doubled nursery size of thread %p to %s\n", t, sz_str);
                        } else {
                            fprintf(stderr, "[GC-WARNING] Failed to allocate memory to double nursery size of thread %p\n", t);
                        }
                        t->consecutive_high_promotions = 0;
                    }
                } else {
                    t->consecutive_high_promotions = 0;
                }
            }
        }
    }

    uint64_t old_gen_used = old_gen_active_free - old_gen_active_start;
    uint64_t old_gen_total = old_gen_active_end - old_gen_active_start;
    double percent_full = old_gen_total > 0 ? ((double)old_gen_used / old_gen_total) * 100.0 : 0.0;

    if (gc_verbose == 1) {
        if (gc_in_major_cycle) {
            fprintf(stderr, "[GC] %.0f%% of oldgen size full after move\n", percent_full);
            
            if (percent_full > 50.0) {
                consecutive_high_old_gen_majors++;
                if (consecutive_high_old_gen_majors >= 2) {
                    old_gen_resize_pending = 1;
                    fprintf(stderr, "[GC] Old Gen fullness exceeded 50%% after two consecutive Major GCs. Resize pending...\n");
                    consecutive_high_old_gen_majors = 0;
                }
            } else {
                consecutive_high_old_gen_majors = 0;
            }
        } else {
            uint64_t bytes_moved = old_gen_active_free - initial_old_gen_active_free;
            uint64_t total_nursery_size = 0;
            for (int i = 0; i < active_thread_count; i++) {
                thread_t* t = active_threads[i];
                if (t && t->initialized && t->nursery_start) {
                    total_nursery_size += (t->nursery_end - t->nursery_start);
                }
            }
            double combined_percent = total_nursery_size > 0 ? ((double)bytes_moved / total_nursery_size) * 100.0 : 0.0;
            char nursery_str[32];
            format_bytes(nursery_str, sizeof(nursery_str), total_nursery_size);
            fprintf(stderr, "[GC] %.0f%% of %s moved to old gen\n", combined_percent, nursery_str);
        }
    }

    if (gc_in_major_cycle) {
        sweep_native_handles(gc_cycle_count);
    }

    refresh_nursery_registers(current_thread_descriptor);
    current_thread_descriptor->last_seen_gc_cycle = gc_cycle_count;

    resume_all_threads();
}

void scheme_collect_garbage() {
    thread_t* self = current_thread_descriptor;
    if (self) {
        scheme_rt_mutex_lock(&resume_mutex);
        if (__atomic_load_n(&gc_in_progress, __ATOMIC_SEQ_CST)) {
            self->state = THREAD_SUSPENDED;
            
            void* rbp_val;
            void* rsp_val;
            asm("movq %%rbp, %0" : "=r"(rbp_val));
            asm("movq %%rsp, %0" : "=r"(rsp_val));
            self->saved_rbp = rbp_val;
            self->saved_rsp = rsp_val;
            
            sem_post(&suspend_ack_sem);
            
            while (self->state == THREAD_SUSPENDED) {
                scheme_rt_cond_wait(&resume_cond, &resume_mutex);
            }
            scheme_rt_mutex_unlock(&resume_mutex);
            
            refresh_nursery_registers(self);
            self->last_seen_gc_cycle = gc_cycle_count;
            return;
        }
        scheme_rt_mutex_unlock(&resume_mutex);
    }

    uint64_t total_nursery_size = 0;
    scheme_rt_mutex_lock(&thread_table_mutex);
    for (int i = 0; i < active_thread_count; i++) {
        total_nursery_size += (active_threads[i]->nursery_end - active_threads[i]->nursery_start);
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);

    if ((uint64_t)(old_gen_active_end - old_gen_active_free) < total_nursery_size || old_gen_resize_pending) {
        if (old_gen_resize_pending) {
            fprintf(stderr, "[GC] Escalating minor GC to Major GC to process old gen resize...\n");
        } else {
            fprintf(stderr, "[GC] Low Old Gen space. Running Major GC first...\n");
        }
        scheme_collect_garbage_major();
        if ((uint64_t)(old_gen_active_end - old_gen_active_free) < total_nursery_size) {
            fprintf(stderr, "[GC] Old Gen remaining space (%lu B) still smaller than nursery size (%lu B) after Major GC. Forcing immediate Old Gen resize...\n",
                    (unsigned long)(old_gen_active_end - old_gen_active_free), (unsigned long)total_nursery_size);
            old_gen_resize_pending = 1;
            scheme_collect_garbage_major();
            if ((uint64_t)(old_gen_active_end - old_gen_active_free) < total_nursery_size) {
                fprintf(stderr, "Fatal Error: Out of memory (Old Gen space too small even after forced Major GC resizing to %lu B).\n", (unsigned long)old_gen_size);
                exit(1);
            }
        }
    }
    scheme_collect_garbage_internal();
}

void scheme_collect_garbage_major() {
    gc_in_major_cycle = 1;
    
    uint64_t occupied = old_gen_active_free - old_gen_active_start;
    uint64_t total_nursery_size = 0;
    scheme_rt_mutex_lock(&thread_table_mutex);
    for (int i = 0; i < active_thread_count; i++) {
        if (active_threads[i] && active_threads[i]->initialized) {
            total_nursery_size += (active_threads[i]->nursery_end - active_threads[i]->nursery_start);
        }
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);

    if (occupied + total_nursery_size > old_gen_size) {
        old_gen_resize_pending = 1;
    }

    int resized = 0;
    uint64_t old_size = old_gen_size;
    uint8_t* old_inactive_to_free = NULL;
    
    if (old_gen_resize_pending) {
        uint64_t new_size = old_gen_size * 2;
        while (occupied + total_nursery_size > new_size) {
            new_size *= 2;
        }
        if (old_gen_max_size > 0 && new_size > old_gen_max_size) {
            new_size = old_gen_max_size;
        }
        if (new_size > old_gen_size) {
            uint8_t* new_inactive = malloc(new_size);
            if (new_inactive) {
                old_inactive_to_free = old_gen_inactive_start;
                old_gen_inactive_start = new_inactive;
                old_gen_inactive_end = new_inactive + new_size;
                old_gen_size = new_size;
                resized = 1;
            } else {
                fprintf(stderr, "[GC-WARNING] Failed to allocate memory to double old gen size to %lu bytes\n", (unsigned long)new_size);
            }
        }
        old_gen_resize_pending = 0;
    }
    
    uint8_t* temp_start = old_gen_active_start;
    uint8_t* temp_end = old_gen_active_end;
    
    old_gen_active_start = old_gen_inactive_start;
    old_gen_active_end = old_gen_inactive_end;
    old_gen_active_free = old_gen_active_start;
    
    old_gen_inactive_start = temp_start;
    old_gen_inactive_end = temp_end;
    
    old_gen_space1 = old_gen_active_start;
    old_gen_space2 = old_gen_inactive_start;
    
    scheme_collect_garbage_internal();

    if (gc_poison == -1) {
        gc_poison = getenv("SCHEME16_GC_POISON") ? 1 : 0;
    }
    if (gc_poison == 1) {
        memset(old_gen_inactive_start, 0x55, old_gen_inactive_end - old_gen_inactive_start);
    }
    
    if (resized) {
        free(old_gen_inactive_start);
        
        if (old_inactive_to_free) {
            free(old_inactive_to_free);
        }
        
        uint8_t* new_inactive = malloc(old_gen_size);
        if (new_inactive) {
            old_gen_inactive_start = new_inactive;
            old_gen_inactive_end = new_inactive + old_gen_size;
            if (gc_poison == 1) {
                memset(old_gen_inactive_start, 0x55, old_gen_size);
            }
            
            old_gen_space1 = old_gen_active_start;
            old_gen_space2 = old_gen_inactive_start;
            
            char old_sz_str[32];
            char new_sz_str[32];
            format_bytes(old_sz_str, sizeof(old_sz_str), old_size);
            format_bytes(new_sz_str, sizeof(new_sz_str), old_gen_size);
            fprintf(stderr, "[GC] Old Gen size doubled from %s to %s\n", old_sz_str, new_sz_str);
        } else {
            fprintf(stderr, "Fatal Error: Failed to allocate second space for doubled old gen of size %lu bytes\n", (unsigned long)old_gen_size);
            exit(1);
        }
    }
    
    gc_in_major_cycle = 0;
}

intptr_t scheme_collect_garbage_custom(intptr_t type, intptr_t debug_val) {
    int is_major = (type != get_symbol("minor") && type != SCHEME_FALSE_VAL);
    int is_debug = (debug_val == SCHEME_TRUE_VAL);
    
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
    int old_gc_verbose = gc_verbose;
    if (is_debug) {
        gc_validate = 1;
        gc_verbose = 1;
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
    
    r15 = nursery_start;
    r14 = nursery_end_effective;
    
    gc_validate = old_gc_validate;
    gc_verbose = old_gc_verbose;
    
    if (is_debug) {
        uint64_t nursery_size = nursery_end - nursery_start;
        uint64_t nursery_used = r15 - nursery_start;
        uint64_t old_gen_used = old_gen_active_free - old_gen_active_start;
        uint64_t old_gen_total = old_gen_active_end - old_gen_active_start;
        fprintf(stderr, "[GC-DEBUG] After GC: Nursery Used: %lu/%lu B, Old Gen Used: %lu/%lu B\n", 
                (unsigned long)nursery_used, (unsigned long)nursery_size, (unsigned long)old_gen_used, (unsigned long)old_gen_total);
    }
    return SCHEME_VOID_VAL;
}

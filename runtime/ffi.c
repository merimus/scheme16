#include "ffi.h"
#include "gc.h"
#include "threads.h"
#include "primitives.h"

intptr_t allocate_c_pointer(void* ptr, uint64_t asid) {
    uint8_t* free_ptr = r15;
    if (free_ptr + 16 > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + 16 > r14) {
            fprintf(stderr, "Fatal: Nursery overflow allocating c-pointer after GC!\n");
            exit(1);
        }
    }
    *(uint64_t*)free_ptr = MAKE_HEADER(sizeof(void*), TYPE_C_POINTER, asid);
    *(void**)(free_ptr + 8) = ptr;
    uint8_t* res_payload = free_ptr + 8;
    r15 = free_ptr + 16;
    return (intptr_t)res_payload | HEAP_PTR_TAG;
}

void* extract_c_pointer(intptr_t val) {
    if (val == SCHEME_FALSE_VAL || val == SCHEME_NIL_VAL) {
        return NULL;
    }
    if ((val & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(val);
        uint64_t type = header & HEAP_TYPE_MASK;
        if (type == TYPE_C_POINTER) {
            return *(void**)UNTAG_HEAP_PTR(val);
        }
        if (type == TYPE_BYTEVECTOR || type == TYPE_STRING) {
            return (void*)UNTAG_HEAP_PTR(val);
        }
    }
    if ((val & FIXNUM_MASK) == FIXNUM_TAG) {
        return (void*)UNTAG_FIXNUM(val);
    }
    return NULL;
}

intptr_t scheme_c_pointer_p(intptr_t val) {
    if ((val & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(val);
        if ((header & HEAP_TYPE_MASK) == TYPE_C_POINTER) {
            return SCHEME_TRUE_VAL;
        }
    }
    return SCHEME_FALSE_VAL;
}

intptr_t scheme_c_null_p(intptr_t val) {
    if (val == SCHEME_FALSE_VAL) return SCHEME_TRUE_VAL;
    if ((val & HEAP_PTR_MASK) == HEAP_PTR_TAG) {
        uint64_t header = GET_OBJECT_HEADER(val);
        if ((header & HEAP_TYPE_MASK) == TYPE_C_POINTER) {
            void* ptr = *(void**)UNTAG_HEAP_PTR(val);
            return SCHEME_BOOL_VAL(ptr == NULL);
        }
    }
    return SCHEME_FALSE_VAL;
}

intptr_t scheme_c_null_pointer(uint64_t asid) {
    return allocate_c_pointer(NULL, asid);
}

intptr_t scheme_c_pointer_to_address(intptr_t val) {
    void* ptr = extract_c_pointer(val);
    return TAG_FIXNUM((intptr_t)ptr);
}

intptr_t scheme_address_to_c_pointer(intptr_t addr_val, uint64_t asid) {
    void* ptr = (void*)UNTAG_FIXNUM(addr_val);
    return allocate_c_pointer(ptr, asid);
}

intptr_t scheme_c_malloc(intptr_t size_val, uint64_t asid) {
    size_t size = (size_t)UNTAG_FIXNUM(size_val);
    void* ptr = malloc(size);
    return allocate_c_pointer(ptr, asid);
}

intptr_t scheme_c_calloc(intptr_t count_val, intptr_t size_val, uint64_t asid) {
    size_t count = (size_t)UNTAG_FIXNUM(count_val);
    size_t size = (size_t)UNTAG_FIXNUM(size_val);
    void* ptr = calloc(count, size);
    return allocate_c_pointer(ptr, asid);
}

intptr_t scheme_c_free(intptr_t ptr_val) {
    void* ptr = extract_c_pointer(ptr_val);
    if (ptr != NULL) {
        free(ptr);
        if ((ptr_val & HEAP_PTR_MASK) == HEAP_PTR_TAG &&
            (GET_OBJECT_HEADER(ptr_val) & HEAP_TYPE_MASK) == TYPE_C_POINTER) {
            *(void**)UNTAG_HEAP_PTR(ptr_val) = NULL;
        }
    }
    return SCHEME_VOID_VAL;
}

intptr_t scheme_make_pinned_bytevector(intptr_t k_val, intptr_t fill_val, uint64_t asid) {
    int64_t byte_count = UNTAG_FIXNUM(k_val);
    if (byte_count < 0) {
        fprintf(stderr, "make-pinned-bytevector: negative size %ld\n", (long)byte_count);
        exit(1);
    }
    intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_BYTEVECTOR, (uint64_t)byte_count, asid);
    uint8_t fill = (fill_val == SCHEME_VOID_VAL) ? 0 : (uint8_t)UNTAG_FIXNUM(fill_val);
    uint8_t* payload = (uint8_t*)UNTAG_HEAP_PTR(oldgen_obj);
    memset(payload, fill, (size_t)byte_count);
    return oldgen_obj;
}

intptr_t scheme_bytevector_to_c_pointer(intptr_t bv_val, uint64_t asid) {
    void* ptr = extract_c_pointer(bv_val);
    return allocate_c_pointer(ptr, asid);
}

intptr_t scheme_c_ref_u8(intptr_t ptr_val, intptr_t offset_val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    return TAG_FIXNUM((intptr_t)base[offset]);
}

intptr_t scheme_c_set_u8(intptr_t ptr_val, intptr_t offset_val, intptr_t val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    base[offset] = (uint8_t)UNTAG_FIXNUM(val);
    return SCHEME_VOID_VAL;
}

intptr_t scheme_c_ref_s32(intptr_t ptr_val, intptr_t offset_val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    int32_t v = *(int32_t*)(base + offset);
    return TAG_FIXNUM((intptr_t)v);
}

intptr_t scheme_c_set_s32(intptr_t ptr_val, intptr_t offset_val, intptr_t val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    *(int32_t*)(base + offset) = (int32_t)UNTAG_FIXNUM(val);
    return SCHEME_VOID_VAL;
}

intptr_t scheme_c_ref_s64(intptr_t ptr_val, intptr_t offset_val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    int64_t v = *(int64_t*)(base + offset);
    return TAG_FIXNUM((intptr_t)v);
}

intptr_t scheme_c_set_s64(intptr_t ptr_val, intptr_t offset_val, intptr_t val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    *(int64_t*)(base + offset) = (int64_t)UNTAG_FIXNUM(val);
    return SCHEME_VOID_VAL;
}

intptr_t scheme_c_ref_f64(intptr_t ptr_val, intptr_t offset_val, uint64_t asid) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    double v = *(double*)(base + offset);
    return allocate_flonum(v, asid);
}

intptr_t scheme_c_set_f64(intptr_t ptr_val, intptr_t offset_val, intptr_t val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    double v;
    if ((val & HEAP_PTR_MASK) == HEAP_PTR_TAG &&
        (GET_OBJECT_HEADER(val) & HEAP_TYPE_MASK) == TYPE_FLONUM) {
        v = *(double*)UNTAG_HEAP_PTR(val);
    } else {
        v = (double)UNTAG_FIXNUM(val);
    }
    *(double*)(base + offset) = v;
    return SCHEME_VOID_VAL;
}

intptr_t scheme_c_ref_pointer(intptr_t ptr_val, intptr_t offset_val, uint64_t asid) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    void* p = *(void**)(base + offset);
    return allocate_c_pointer(p, asid);
}

intptr_t scheme_c_set_pointer(intptr_t ptr_val, intptr_t offset_val, intptr_t val) {
    uint8_t* base = (uint8_t*)extract_c_pointer(ptr_val);
    intptr_t offset = UNTAG_FIXNUM(offset_val);
    *(void**)(base + offset) = extract_c_pointer(val);
    return SCHEME_VOID_VAL;
}

intptr_t scheme_c_string_to_string(intptr_t ptr_val, uint64_t asid) {
    (void)asid;
    const char* s = (const char*)extract_c_pointer(ptr_val);
    if (!s) return SCHEME_FALSE_VAL;
    return allocate_string(s);
}

intptr_t scheme_string_to_c_string(intptr_t str_val, uint64_t asid) {
    const char* s = (const char*)extract_c_pointer(str_val);
    if (!s) return allocate_c_pointer(NULL, asid);
    char* copy = strdup(s);
    return allocate_c_pointer(copy, asid);
}

intptr_t scheme_foreign_load_library(intptr_t path_val, uint64_t asid) {
    const char* path = NULL;
    if (path_val != SCHEME_FALSE_VAL && path_val != SCHEME_NIL_VAL) {
        path = (const char*)extract_c_pointer(path_val);
        if (path && strlen(path) == 0) path = NULL;
    }
    void* handle = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    if (!handle) {
        return SCHEME_FALSE_VAL;
    }
    return allocate_c_pointer(handle, asid);
}

intptr_t scheme_foreign_dlsym(intptr_t handle_val, intptr_t sym_val, uint64_t asid) {
    void* handle = extract_c_pointer(handle_val);
    const char* sym = (const char*)extract_c_pointer(sym_val);
    if (!sym) return SCHEME_FALSE_VAL;
    void* fn = dlsym(handle ? handle : RTLD_DEFAULT, sym);
    if (!fn) return SCHEME_FALSE_VAL;
    return allocate_c_pointer(fn, asid);
}

intptr_t scheme_foreign_dlerror(uint64_t asid) {
    (void)asid;
    const char* err = dlerror();
    if (!err) return SCHEME_FALSE_VAL;
    return allocate_string(err);
}

// ============================================================================
// C-to-Scheme Callback Trampolines
// ============================================================================

typedef struct {
    intptr_t closure_val;
    int argc;
    int arg_types[4]; // 0 = int/fixnum, 1 = pointer/c-pointer
    int ret_type;     // 0 = int/fixnum, 1 = pointer/c-pointer
    int active;
} ffi_callback_entry_t;

static scheme_rt_mutex_t ffi_callbacks_mutex = SCHEME_RT_MUTEX_INITIALIZER;
static ffi_callback_entry_t ffi_callbacks[MAX_FFI_CALLBACKS] GUARDED_BY(ffi_callbacks_mutex);

void gc_scan_ffi_roots(void) REQUIRES(thread_table_mutex) EXCLUDES(ffi_callbacks_mutex) {
    scheme_rt_mutex_lock(&ffi_callbacks_mutex);
    for (int i = 0; i < MAX_FFI_CALLBACKS; i++) {
        if (ffi_callbacks[i].active && is_heap_ptr(ffi_callbacks[i].closure_val)) {
            ffi_callbacks[i].closure_val = forward(ffi_callbacks[i].closure_val);
        }
    }
    scheme_rt_mutex_unlock(&ffi_callbacks_mutex);
}

extern intptr_t evacuate_value_local(thread_t* self, intptr_t val);

void gc_scan_ffi_roots_local(thread_t* self) EXCLUDES(ffi_callbacks_mutex) {
    if (!self || !self->nursery_start) return;
    scheme_rt_mutex_lock(&ffi_callbacks_mutex);
    for (int i = 0; i < MAX_FFI_CALLBACKS; i++) {
        if (ffi_callbacks[i].active && is_heap_ptr(ffi_callbacks[i].closure_val)) {
            uint8_t* ptr = (uint8_t*)UNTAG_HEAP_PTR(ffi_callbacks[i].closure_val);
            if (ptr >= self->nursery_start && ptr < self->nursery_end) {
                ffi_callbacks[i].closure_val = evacuate_value_local(self, ffi_callbacks[i].closure_val);
            }
        }
    }
    scheme_rt_mutex_unlock(&ffi_callbacks_mutex);
}

static intptr_t call_scheme_closure_with_args(intptr_t proc_val, int argc, intptr_t* args) {
    intptr_t* closure = (intptr_t*)UNTAG_HEAP_PTR(proc_val);
    void* entry_label = (void*)closure[0];

    register intptr_t r10_val asm("r10") = proc_val;
    register void* r11_entry asm("r11") = entry_label;
    register intptr_t rax_val asm("rax") = argc;
    register intptr_t rdi_val asm("rdi") = argc > 0 ? args[0] : 0;
    register intptr_t rsi_val asm("rsi") = argc > 1 ? args[1] : 0;
    register intptr_t rdx_val asm("rdx") = argc > 2 ? args[2] : 0;
    register intptr_t rcx_val asm("rcx") = argc > 3 ? args[3] : 0;

    intptr_t res;
    asm volatile (
        "pushq %%rbp\n\t"
        "pushq %%rbx\n\t"
        "pushq %%r12\n\t"
        "pushq %%r13\n\t"
        "pushq %%r14\n\t"
        "pushq %%r15\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r8\n\t"
        "movq %%fs:(%%r8), %%r8\n\t"
        "movq 176(%%r8), %%r15\n\t"
        "movq 184(%%r8), %%r14\n\t"
        "xorq %%rbp, %%rbp\n\t"
        "xorq %%rbx, %%rbx\n\t"
        "xorq %%r12, %%r12\n\t"
        "xorq %%r13, %%r13\n\t"
        "call *%%r11\n\t"
        "movq current_thread_descriptor@gottpoff(%%rip), %%r8\n\t"
        "movq %%fs:(%%r8), %%r8\n\t"
        "movq %%r15, 176(%%r8)\n\t"
        "popq %%r15\n\t"
        "popq %%r14\n\t"
        "popq %%r13\n\t"
        "popq %%r12\n\t"
        "popq %%rbx\n\t"
        "popq %%rbp\n\t"
        : "=a"(res), "+r"(r10_val), "+r"(r11_entry), "+r"(rdi_val), "+r"(rsi_val), "+r"(rdx_val), "+r"(rcx_val)
        : "r"(rax_val)
        : "r8", "r9", "memory"
    );
    return res;
}

static intptr_t scheme_ffi_trampoline_dispatch(int slot, intptr_t c0, intptr_t c1, intptr_t c2, intptr_t c3) EXCLUDES(ffi_callbacks_mutex) {
    scheme_rt_mutex_lock(&ffi_callbacks_mutex);
    ffi_callback_entry_t cb_copy = ffi_callbacks[slot];
    scheme_rt_mutex_unlock(&ffi_callbacks_mutex);
    if (!cb_copy.active) return 0;

    // Ensure enough nursery space for all pointer wrapper arguments before saving/clearing last_scheme_rbp
    if (r15 + (uint64_t)cb_copy.argc * 16 > r14) {
        scheme_collect_garbage();
        scheme_rt_mutex_lock(&ffi_callbacks_mutex);
        cb_copy.closure_val = ffi_callbacks[slot].closure_val;
        scheme_rt_mutex_unlock(&ffi_callbacks_mutex);
    }

    intptr_t raw[4] = { c0, c1, c2, c3 };
    intptr_t scheme_args[4] = { 0, 0, 0, 0 };
    for (int i = 0; i < cb_copy.argc; i++) {
        if (cb_copy.arg_types[i] == 1) {
            scheme_args[i] = allocate_c_pointer((void*)raw[i], 0);
        } else {
            scheme_args[i] = TAG_FIXNUM(raw[i]);
        }
    }

    thread_t* self = current_thread_descriptor;
    void* prev_last_rbp = self->last_scheme_rbp;
    void* prev_ret_addr = self->blocking_c_call_return_address;
    int prev_in_c = in_c_runtime;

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
    in_c_runtime = 0;

    intptr_t res = call_scheme_closure_with_args(cb_copy.closure_val, cb_copy.argc, scheme_args);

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
    in_c_runtime = prev_in_c;

    if (cb_copy.ret_type == 1) {
        return (intptr_t)extract_c_pointer(res);
    }
    return UNTAG_FIXNUM(res);
}

#define DEFINE_FFI_TRAMPOLINE(N) \
    static intptr_t scheme_ffi_trampoline_##N(intptr_t a0, intptr_t a1, intptr_t a2, intptr_t a3) { \
        return scheme_ffi_trampoline_dispatch(N, a0, a1, a2, a3); \
    }

DEFINE_FFI_TRAMPOLINE(0)
DEFINE_FFI_TRAMPOLINE(1)
DEFINE_FFI_TRAMPOLINE(2)
DEFINE_FFI_TRAMPOLINE(3)
DEFINE_FFI_TRAMPOLINE(4)
DEFINE_FFI_TRAMPOLINE(5)
DEFINE_FFI_TRAMPOLINE(6)
DEFINE_FFI_TRAMPOLINE(7)
DEFINE_FFI_TRAMPOLINE(8)
DEFINE_FFI_TRAMPOLINE(9)
DEFINE_FFI_TRAMPOLINE(10)
DEFINE_FFI_TRAMPOLINE(11)
DEFINE_FFI_TRAMPOLINE(12)
DEFINE_FFI_TRAMPOLINE(13)
DEFINE_FFI_TRAMPOLINE(14)
DEFINE_FFI_TRAMPOLINE(15)
DEFINE_FFI_TRAMPOLINE(16)
DEFINE_FFI_TRAMPOLINE(17)
DEFINE_FFI_TRAMPOLINE(18)
DEFINE_FFI_TRAMPOLINE(19)
DEFINE_FFI_TRAMPOLINE(20)
DEFINE_FFI_TRAMPOLINE(21)
DEFINE_FFI_TRAMPOLINE(22)
DEFINE_FFI_TRAMPOLINE(23)
DEFINE_FFI_TRAMPOLINE(24)
DEFINE_FFI_TRAMPOLINE(25)
DEFINE_FFI_TRAMPOLINE(26)
DEFINE_FFI_TRAMPOLINE(27)
DEFINE_FFI_TRAMPOLINE(28)
DEFINE_FFI_TRAMPOLINE(29)
DEFINE_FFI_TRAMPOLINE(30)
DEFINE_FFI_TRAMPOLINE(31)

static void* ffi_trampoline_table[MAX_FFI_CALLBACKS] = {
    (void*)scheme_ffi_trampoline_0,  (void*)scheme_ffi_trampoline_1,
    (void*)scheme_ffi_trampoline_2,  (void*)scheme_ffi_trampoline_3,
    (void*)scheme_ffi_trampoline_4,  (void*)scheme_ffi_trampoline_5,
    (void*)scheme_ffi_trampoline_6,  (void*)scheme_ffi_trampoline_7,
    (void*)scheme_ffi_trampoline_8,  (void*)scheme_ffi_trampoline_9,
    (void*)scheme_ffi_trampoline_10, (void*)scheme_ffi_trampoline_11,
    (void*)scheme_ffi_trampoline_12, (void*)scheme_ffi_trampoline_13,
    (void*)scheme_ffi_trampoline_14, (void*)scheme_ffi_trampoline_15,
    (void*)scheme_ffi_trampoline_16, (void*)scheme_ffi_trampoline_17,
    (void*)scheme_ffi_trampoline_18, (void*)scheme_ffi_trampoline_19,
    (void*)scheme_ffi_trampoline_20, (void*)scheme_ffi_trampoline_21,
    (void*)scheme_ffi_trampoline_22, (void*)scheme_ffi_trampoline_23,
    (void*)scheme_ffi_trampoline_24, (void*)scheme_ffi_trampoline_25,
    (void*)scheme_ffi_trampoline_26, (void*)scheme_ffi_trampoline_27,
    (void*)scheme_ffi_trampoline_28, (void*)scheme_ffi_trampoline_29,
    (void*)scheme_ffi_trampoline_30, (void*)scheme_ffi_trampoline_31
};

// sig_val encoded as fixnum:
// bits [0..2]: argc (0..4)
// bits [3..10]: 2 bits per arg type (0 = int/fixnum, 1 = pointer/c-pointer)
// bits [11..12]: ret_type (0 = int/fixnum, 1 = pointer/c-pointer)
intptr_t scheme_make_c_callback(intptr_t closure_val, intptr_t sig_val, uint64_t asid) EXCLUDES(ffi_callbacks_mutex) {
    int64_t sig = UNTAG_FIXNUM(sig_val);
    int argc = (int)(sig & 0x7);
    int ret_type = (int)((sig >> 11) & 0x3);
    void* tramp_ptr = NULL;
    scheme_rt_mutex_lock(&ffi_callbacks_mutex);
    for (int i = 0; i < MAX_FFI_CALLBACKS; i++) {
        if (!ffi_callbacks[i].active || ffi_callbacks[i].closure_val == closure_val) {
            ffi_callbacks[i].closure_val = closure_val;
            ffi_callbacks[i].argc = argc;
            for (int j = 0; j < 4; j++) {
                ffi_callbacks[i].arg_types[j] = (int)((sig >> (3 + j * 2)) & 0x3);
            }
            ffi_callbacks[i].ret_type = ret_type;
            ffi_callbacks[i].active = 1;
            tramp_ptr = ffi_trampoline_table[i];
            break;
        }
    }
    scheme_rt_mutex_unlock(&ffi_callbacks_mutex);
    if (tramp_ptr != NULL) {
        return allocate_c_pointer(tramp_ptr, asid);
    }
    fprintf(stderr, "Fatal: FFI callback table full (max %d)\n", MAX_FFI_CALLBACKS);
    exit(1);
}

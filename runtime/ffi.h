#ifndef FFI_H
#define FFI_H

#include "runtime.h"

// Core C pointer allocation & extraction
intptr_t allocate_c_pointer(void* ptr, uint64_t asid);
void* extract_c_pointer(intptr_t val);

// Scheme-level C pointer primitives
intptr_t scheme_c_pointer_p(intptr_t val);
intptr_t scheme_c_null_p(intptr_t val);
intptr_t scheme_c_null_pointer(uint64_t asid);
intptr_t scheme_c_pointer_to_address(intptr_t val);
intptr_t scheme_address_to_c_pointer(intptr_t addr_val, uint64_t asid);

// C heap memory management & pinned heap objects
intptr_t scheme_c_malloc(intptr_t size_val, uint64_t asid);
intptr_t scheme_c_calloc(intptr_t count_val, intptr_t size_val, uint64_t asid);
intptr_t scheme_c_free(intptr_t ptr_val);
intptr_t scheme_make_pinned_bytevector(intptr_t k_val, intptr_t fill_val, uint64_t asid);
intptr_t scheme_bytevector_to_c_pointer(intptr_t bv_val, uint64_t asid);

// Zero-copy C memory / struct accessors
intptr_t scheme_c_ref_u8(intptr_t ptr_val, intptr_t offset_val);
intptr_t scheme_c_set_u8(intptr_t ptr_val, intptr_t offset_val, intptr_t val);
intptr_t scheme_c_ref_s32(intptr_t ptr_val, intptr_t offset_val);
intptr_t scheme_c_set_s32(intptr_t ptr_val, intptr_t offset_val, intptr_t val);
intptr_t scheme_c_ref_s64(intptr_t ptr_val, intptr_t offset_val);
intptr_t scheme_c_set_s64(intptr_t ptr_val, intptr_t offset_val, intptr_t val);
intptr_t scheme_c_ref_f64(intptr_t ptr_val, intptr_t offset_val, uint64_t asid);
intptr_t scheme_c_set_f64(intptr_t ptr_val, intptr_t offset_val, intptr_t val);
intptr_t scheme_c_ref_pointer(intptr_t ptr_val, intptr_t offset_val, uint64_t asid);
intptr_t scheme_c_set_pointer(intptr_t ptr_val, intptr_t offset_val, intptr_t val);

// C string conversions
intptr_t scheme_c_string_to_string(intptr_t ptr_val, uint64_t asid);
intptr_t scheme_string_to_c_string(intptr_t str_val, uint64_t asid);

// Dynamic linker interface (dlopen / dlsym / dlerror)
intptr_t scheme_foreign_load_library(intptr_t path_val, uint64_t asid);
intptr_t scheme_foreign_dlsym(intptr_t handle_val, intptr_t sym_val, uint64_t asid);
intptr_t scheme_foreign_dlerror(uint64_t asid);

// C-to-Scheme callback trampolines
#define MAX_FFI_CALLBACKS 32
intptr_t scheme_make_c_callback(intptr_t closure_val, intptr_t sig_val, uint64_t asid);
void gc_scan_ffi_roots(void) REQUIRES(thread_table_mutex);
void gc_scan_ffi_roots_local(thread_t* self);

#endif // FFI_H

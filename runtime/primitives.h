#ifndef PRIMITIVES_H
#define PRIMITIVES_H

#include "runtime.h"

// Symbol table and string helpers
intptr_t get_symbol(const char* name);
const char* get_symbol_name(intptr_t sym);
intptr_t allocate_pair(intptr_t car, intptr_t cdr);
intptr_t allocate_string(const char* str);
intptr_t allocate_flonum(double val, uint64_t asid);

void scheme_arity_error(intptr_t expected, intptr_t got);
void scheme_nursery_oom(void);

// String & Memory Primitives
intptr_t scheme_string_append_safepoint(intptr_t* str1_slot, intptr_t* str2_slot);
intptr_t scheme_bytevector_slice_to_string_safepoint(intptr_t* bv_slot, intptr_t start_val, intptr_t end_val);
intptr_t scheme_allocate_raw_oldgen_object(intptr_t type, intptr_t size_val, intptr_t asid);

// Time Primitives
intptr_t scheme_current_second(void);
intptr_t scheme_current_jiffy(void);

// Arithmetic, Math & Flonum Primitives
intptr_t scheme_quotient(intptr_t x, intptr_t y);
intptr_t scheme_remainder(intptr_t x, intptr_t y);
intptr_t scheme_modulo(intptr_t x, intptr_t y);
intptr_t scheme_integer_to_flonum(intptr_t x);

// System & OS Primitives
intptr_t scheme_command_line(void);
intptr_t scheme_get_environment_variable(intptr_t key_string_ptr);
intptr_t scheme_gensym(void);
void scheme_set_gensym_namespace(const char* prefix);
intptr_t scheme_symbol_to_string(intptr_t sym);
intptr_t scheme_string_to_symbol(intptr_t str);

// I/O & Output Primitives
intptr_t scheme_sys_open(intptr_t path_str, intptr_t flags, intptr_t mode);
intptr_t scheme_sys_read(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val);
intptr_t scheme_sys_write(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val);
void fprint_value(FILE* out, intptr_t val);
void print_value(intptr_t val);
void scheme_error_begin(intptr_t msg);
void scheme_error_end(intptr_t vals);

#endif // PRIMITIVES_H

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

// String & Memory Primitives
intptr_t scheme_string_append(intptr_t str1_val, intptr_t str2_val);
intptr_t scheme_string_append_safepoint(intptr_t* str1_slot, intptr_t* str2_slot);
intptr_t scheme_string_append_multi(intptr_t list_val);
intptr_t scheme_bytevector_copy_bytes(intptr_t to_val, intptr_t at_val, intptr_t from_val, intptr_t start_val, intptr_t end_val);
intptr_t scheme_code_to_string(intptr_t code_val);
intptr_t scheme_bytevector_slice_to_string(intptr_t bv_val, intptr_t start_val, intptr_t end_val);
intptr_t scheme_bytevector_slice_to_string_safepoint(intptr_t* bv_slot, intptr_t start_val, intptr_t end_val);
intptr_t scheme_make_vector(intptr_t size, intptr_t init_val, uint64_t asid);
intptr_t scheme_allocate_raw_oldgen_object(intptr_t type, intptr_t size_val, intptr_t asid);
intptr_t scheme_make_bytevector(intptr_t size, intptr_t init_val, uint64_t asid);
intptr_t scheme_string_length(intptr_t str);
intptr_t scheme_string_ref_int(intptr_t str, intptr_t k);
intptr_t scheme_string_set_int(intptr_t str, intptr_t k, intptr_t char_code);
intptr_t scheme_string_equal(intptr_t s1, intptr_t s2);

// Time Primitives
intptr_t scheme_current_second(void);
intptr_t scheme_current_jiffy(void);

// Arithmetic, Math & Flonum Primitives
intptr_t scheme_quotient(intptr_t x, intptr_t y);
intptr_t scheme_remainder(intptr_t x, intptr_t y);
intptr_t scheme_modulo(intptr_t x, intptr_t y);
intptr_t scheme_bitwise_and(intptr_t a, intptr_t b);
intptr_t scheme_bitwise_or(intptr_t a, intptr_t b);
intptr_t scheme_bitwise_xor(intptr_t a, intptr_t b);
intptr_t scheme_bitwise_not(intptr_t a);
intptr_t scheme_arithmetic_shift(intptr_t a, intptr_t b);
intptr_t scheme_sin(intptr_t x);
intptr_t scheme_cos(intptr_t x);
intptr_t scheme_tan(intptr_t x);
intptr_t scheme_asin(intptr_t x);
intptr_t scheme_acos(intptr_t x);
intptr_t scheme_atan(intptr_t x);
intptr_t scheme_atan2(intptr_t y, intptr_t x);
intptr_t scheme_log(intptr_t x);
intptr_t scheme_exp(intptr_t x);
intptr_t scheme_sqrt(intptr_t x);
intptr_t scheme_nan_p(intptr_t x);
intptr_t scheme_infinite_p(intptr_t x);
intptr_t scheme_finite_p(intptr_t x);
intptr_t scheme_flonum_p(intptr_t x);
intptr_t scheme_integer_to_flonum(intptr_t x);
intptr_t scheme_flonum_to_integer(intptr_t x);

// System & OS Primitives
intptr_t scheme_command_line(void);
intptr_t scheme_get_environment_variable(intptr_t key_string_ptr);
intptr_t scheme_file_exists(intptr_t filename_ptr);
intptr_t scheme_delete_file(intptr_t filename_ptr);
intptr_t scheme_gensym(void);
void scheme_set_gensym_namespace(const char* prefix);
intptr_t scheme_symbol_to_string(intptr_t sym);
intptr_t scheme_string_to_symbol(intptr_t str);
intptr_t scheme_symbol_hash(intptr_t sym);

// I/O & Output Primitives
intptr_t scheme_write_char_int(intptr_t code);
intptr_t scheme_sys_open(intptr_t path_str, intptr_t flags, intptr_t mode);
intptr_t scheme_sys_read(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val);
intptr_t scheme_sys_write(intptr_t fd_val, intptr_t bv_val, intptr_t offset_val, intptr_t count_val);
intptr_t scheme_sys_close(intptr_t fd_val);
void scheme_display(intptr_t val);
void print_value(intptr_t val);

#endif // PRIMITIVES_H

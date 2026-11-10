#ifndef BIGNUM_H
#define BIGNUM_H

#include <stdint.h>
#include <stdio.h>
#include "runtime.h"

// Core bignum allocation & inspection
intptr_t allocate_bignum(int64_t sign, uint32_t n_limbs, uint64_t asid);
int is_bignum(intptr_t val);
uint32_t bignum_limb_count(intptr_t bn);
uint32_t* bignum_limbs(intptr_t bn);
int64_t bignum_sign(intptr_t bn);

// Conversion & printing
double scheme_number_to_double(intptr_t val);
void fbignum_print(FILE* out, intptr_t bn);
void bignum_print(intptr_t bn);

// Primitives for Scheme binding
intptr_t scheme_bignum_make(intptr_t sign_val, intptr_t limbs_val);
intptr_t scheme_register_bignum_handler(intptr_t closure_val);

intptr_t scheme_bin_eq(intptr_t x, intptr_t y);
intptr_t scheme_bin_lt(intptr_t x, intptr_t y);
intptr_t scheme_bin_gt(intptr_t x, intptr_t y);
intptr_t scheme_bin_le(intptr_t x, intptr_t y);
intptr_t scheme_bin_ge(intptr_t x, intptr_t y);

intptr_t scheme_bin_add(intptr_t x, intptr_t y);
intptr_t scheme_bin_sub(intptr_t x, intptr_t y);
intptr_t scheme_bin_mul(intptr_t x, intptr_t y);

intptr_t bignum_quotient(intptr_t x, intptr_t y);
intptr_t bignum_remainder(intptr_t x, intptr_t y);
intptr_t bignum_modulo(intptr_t x, intptr_t y);

#endif

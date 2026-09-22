#ifndef BIGNUM_H
#define BIGNUM_H

#include <stdint.h>
#include "runtime.h"

// Core bignum allocation & inspection
intptr_t allocate_bignum(int64_t sign, uint32_t n_limbs, uint64_t asid);
int is_bignum(intptr_t val);
uint32_t bignum_limb_count(intptr_t bn);
uint32_t* bignum_limbs(intptr_t bn);
int64_t bignum_sign(intptr_t bn);

// Normalization & conversion
intptr_t bignum_normalize(intptr_t bn);
intptr_t bignum_from_int64(int64_t val);
int64_t bignum_to_int64(intptr_t bn);
double scheme_number_to_double(intptr_t val);
int is_integer(intptr_t val);
void bignum_print(intptr_t bn);

// Primitives for Scheme binding
intptr_t scheme_bignum_p(intptr_t x);
intptr_t scheme_bignum_make(intptr_t sign_val, intptr_t limbs_val);
intptr_t scheme_bignum_ref(intptr_t bn, intptr_t idx_val);
intptr_t scheme_bignum_set(intptr_t bn, intptr_t idx_val, intptr_t val);
intptr_t scheme_bignum_sign(intptr_t bn);
intptr_t scheme_bignum_length(intptr_t bn);
intptr_t scheme_bignum_normalize(intptr_t bn);
intptr_t scheme_bignum_abs(intptr_t bn);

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

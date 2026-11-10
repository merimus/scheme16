#include "bignum.h"
#include "gc.h"
#include "primitives.h"
#include "ffi.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

static inline int is_flonum(intptr_t val) {
    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 0;
    uint64_t header = GET_OBJECT_HEADER(val);
    return (header & HEAP_TYPE_MASK) == TYPE_FLONUM;
}

double scheme_number_to_double(intptr_t val) {
    if ((val & FIXNUM_MASK) == FIXNUM_TAG) return (double)UNTAG_FIXNUM(val);
    if (is_flonum(val)) return *(double*)UNTAG_HEAP_PTR(val);
    if (is_bignum(val)) {
        int64_t sign = bignum_sign(val);
        uint32_t count = bignum_limb_count(val);
        uint32_t* limbs = bignum_limbs(val);
        double res = 0.0;
        for (int i = (int)count - 1; i >= 0; i--) {
            res = res * 4294967296.0 + (double)limbs[i];
        }
        return (sign < 0) ? -res : res;
    }
    return 0.0;
}

static inline double to_double(intptr_t val) {
    return scheme_number_to_double(val);
}

int is_bignum(intptr_t val) {
    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 0;
    uint64_t header = GET_OBJECT_HEADER(val);
    if (header & (1ULL << 63)) return 0;
    return (header & HEAP_TYPE_MASK) == TYPE_BIGNUM;
}

uint32_t bignum_limb_count(intptr_t bn) {
    uint64_t header = GET_OBJECT_HEADER(bn);
    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    if (payload_size < 8) return 0;
    return (uint32_t)((payload_size - 8) / 4);
}

uint32_t* bignum_limbs(intptr_t bn) {
    return (uint32_t*)((uint8_t*)UNTAG_HEAP_PTR(bn) + 8);
}

int64_t bignum_sign(intptr_t bn) {
    return *(int64_t*)UNTAG_HEAP_PTR(bn);
}

intptr_t allocate_bignum(int64_t sign, uint32_t n_limbs, uint64_t asid) {
    if (n_limbs == 0) n_limbs = 1;
    uint64_t payload_size = 8 + (uint64_t)n_limbs * 4;
    uint64_t aligned_payload_size = (payload_size + 7) & ~7ULL;
    uint64_t total_alloc = aligned_payload_size + 8;

    uint8_t* free_ptr = r15;
    if (free_ptr + total_alloc > r14) {
        scheme_collect_garbage();
        free_ptr = r15;
        if (free_ptr + total_alloc > r14) {
            intptr_t oldgen_obj = scheme_allocate_raw_oldgen_object(TYPE_BIGNUM, (intptr_t)payload_size, (intptr_t)asid);
            uint8_t* payload = (uint8_t*)UNTAG_HEAP_PTR(oldgen_obj);
            *(int64_t*)payload = sign;
            memset(payload + 8, 0, aligned_payload_size - 8);
            return oldgen_obj;
        }
    }
    *(uint64_t*)free_ptr = MAKE_HEADER(payload_size, TYPE_BIGNUM, asid);
    uint8_t* payload = free_ptr + 8;
    *(int64_t*)payload = sign;
    memset(payload + 8, 0, aligned_payload_size - 8);
    r15 = free_ptr + total_alloc;
    return (intptr_t)payload | HEAP_PTR_TAG;
}

intptr_t scheme_bignum_make(intptr_t sign_val, intptr_t limbs_val) {
    int64_t sign = sign_val >> 3;
    uint32_t n_limbs = (uint32_t)(limbs_val >> 3);
    return allocate_bignum(sign, n_limbs, 0);
}

intptr_t scheme_register_bignum_handler(intptr_t closure_val) {
    if (scheme_bignum_handler_closure == SCHEME_FALSE_VAL) {
        scheme_bignum_handler_closure = closure_val;
    }
    return SCHEME_VOID_VAL;
}

#define BIGNUM_STACK_LIMBS 1024

void fbignum_print(FILE* out, intptr_t bn) {
    if (!is_bignum(bn)) return;
    if (bignum_sign(bn) < 0) {
        fputs("-", out);
    }
    uint32_t n = bignum_limb_count(bn);
    if (n == 0) {
        fputs("0", out);
        return;
    }
    uint32_t* temp = (uint32_t*)malloc(n * sizeof(uint32_t));
    if (!temp) {
        fprintf(stderr, "Fatal: Out of memory in bignum_print!\n");
        exit(1);
    }
    uint32_t* src = bignum_limbs(bn);
    for (uint32_t i = 0; i < n; i++) temp[i] = src[i];

    uint32_t rems_stack[BIGNUM_STACK_LIMBS];
    uint32_t* rems = rems_stack;
    int rems_cap = BIGNUM_STACK_LIMBS;
    int rem_count = 0;

    uint32_t active_len = n;
    while (active_len > 0 && temp[active_len - 1] == 0) {
        active_len--;
    }

    while (active_len > 0) {
        uint64_t rem = 0;
        for (int i = (int)active_len - 1; i >= 0; i--) {
            uint64_t cur = (rem << 32) | temp[i];
            temp[i] = (uint32_t)(cur / 1000000000ULL);
            rem = cur % 1000000000ULL;
        }
        if (rem_count >= rems_cap) {
            int new_cap = rems_cap * 2;
            uint32_t* new_rems = (uint32_t*)malloc(new_cap * sizeof(uint32_t));
            if (!new_rems) {
                fprintf(stderr, "Fatal: Out of memory in bignum_print!\n");
                exit(1);
            }
            memcpy(new_rems, rems, rem_count * sizeof(uint32_t));
            if (rems != rems_stack) free(rems);
            rems = new_rems;
            rems_cap = new_cap;
        }
        rems[rem_count++] = (uint32_t)rem;
        while (active_len > 0 && temp[active_len - 1] == 0) {
            active_len--;
        }
    }
    free(temp);

    if (rem_count == 0) {
        fputs("0", out);
        if (rems != rems_stack) free(rems);
        return;
    }
    fprintf(out, "%u", rems[rem_count - 1]);
    for (int i = rem_count - 2; i >= 0; i--) {
        fprintf(out, "%09u", rems[i]);
    }
    if (rems != rems_stack) {
        free(rems);
    }
}

void bignum_print(intptr_t bn) {
    fbignum_print(stdout, bn);
}

static intptr_t call_bignum_handler(int op, intptr_t x, intptr_t y) {
    if (!is_heap_ptr(scheme_bignum_handler_closure)) {
        fprintf(stderr, "Fatal: scheme_bignum_handler_closure not registered!\n");
        exit(1);
    }
    intptr_t args[3] = { TAG_FIXNUM(op), x, y };
    return scheme_call_closure(scheme_bignum_handler_closure, 3, args);
}

intptr_t scheme_bin_eq(intptr_t x, intptr_t y) {
    if (x == y) return SCHEME_TRUE_VAL;
    if (is_flonum(x) || is_flonum(y)) return SCHEME_BOOL_VAL(to_double(x) == to_double(y));
    if (((x | y) & 7) == 0) return SCHEME_BOOL_VAL(x == y);
    return call_bignum_handler(6, x, y);
}

intptr_t scheme_bin_lt(intptr_t x, intptr_t y) {
    if (x == y) return SCHEME_FALSE_VAL;
    if (is_flonum(x) || is_flonum(y)) return SCHEME_BOOL_VAL(to_double(x) < to_double(y));
    if (((x | y) & 7) == 0) return SCHEME_BOOL_VAL((int64_t)x < (int64_t)y);
    return call_bignum_handler(7, x, y);
}

intptr_t scheme_bin_gt(intptr_t x, intptr_t y) {
    if (x == y) return SCHEME_FALSE_VAL;
    if (is_flonum(x) || is_flonum(y)) return SCHEME_BOOL_VAL(to_double(x) > to_double(y));
    if (((x | y) & 7) == 0) return SCHEME_BOOL_VAL((int64_t)x > (int64_t)y);
    return call_bignum_handler(8, x, y);
}

intptr_t scheme_bin_le(intptr_t x, intptr_t y) {
    if (x == y) return SCHEME_TRUE_VAL;
    if (is_flonum(x) || is_flonum(y)) return SCHEME_BOOL_VAL(to_double(x) <= to_double(y));
    if (((x | y) & 7) == 0) return SCHEME_BOOL_VAL((int64_t)x <= (int64_t)y);
    return call_bignum_handler(9, x, y);
}

intptr_t scheme_bin_ge(intptr_t x, intptr_t y) {
    if (x == y) return SCHEME_TRUE_VAL;
    if (is_flonum(x) || is_flonum(y)) return SCHEME_BOOL_VAL(to_double(x) >= to_double(y));
    if (((x | y) & 7) == 0) return SCHEME_BOOL_VAL((int64_t)x >= (int64_t)y);
    return call_bignum_handler(10, x, y);
}

intptr_t scheme_bin_add(intptr_t x, intptr_t y) {
    if (is_flonum(x) || is_flonum(y)) {
        return allocate_flonum(to_double(x) + to_double(y), 0);
    }
    return call_bignum_handler(0, x, y);
}

intptr_t scheme_bin_sub(intptr_t x, intptr_t y) {
    if (is_flonum(x) || is_flonum(y)) {
        return allocate_flonum(to_double(x) - to_double(y), 0);
    }
    return call_bignum_handler(1, x, y);
}

intptr_t scheme_bin_mul(intptr_t x, intptr_t y) {
    if (is_flonum(x) || is_flonum(y)) {
        return allocate_flonum(to_double(x) * to_double(y), 0);
    }
    return call_bignum_handler(2, x, y);
}

intptr_t bignum_quotient(intptr_t x, intptr_t y) {
    return call_bignum_handler(3, x, y);
}

intptr_t bignum_remainder(intptr_t x, intptr_t y) {
    return call_bignum_handler(4, x, y);
}

intptr_t bignum_modulo(intptr_t x, intptr_t y) {
    return call_bignum_handler(5, x, y);
}

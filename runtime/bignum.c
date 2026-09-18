#include "bignum.h"
#include "gc.h"
#include "primitives.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

static inline int is_flonum(intptr_t val) {
    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 0;
    uint64_t header = GET_OBJECT_HEADER(val);
    return (header & HEAP_TYPE_MASK) == TYPE_FLONUM;
}

static double to_double(intptr_t val) {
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

int is_bignum(intptr_t val) {
    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 0;
    uint64_t header = GET_OBJECT_HEADER(val);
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

intptr_t bignum_normalize(intptr_t bn) {
    if (!is_bignum(bn)) return bn;
    uint32_t orig_n = bignum_limb_count(bn);
    uint32_t n = orig_n;
    uint32_t* limbs = bignum_limbs(bn);
    while (n > 0 && limbs[n - 1] == 0) {
        n--;
    }
    if (n == 0) {
        return 0; // Fixnum 0
    }
    int64_t sign = bignum_sign(bn);
    if (n == 1) {
        int64_t val = (int64_t)limbs[0] * sign;
        return (intptr_t)(val << 3);
    }
    if (n == 2) {
        uint64_t mag = (uint64_t)limbs[0] | ((uint64_t)limbs[1] << 32);
        if (sign > 0 && mag <= 0x0FFFFFFFFFFFFFFFULL) {
            return (intptr_t)((int64_t)mag << 3);
        }
        if (sign < 0 && mag <= 0x1000000000000000ULL) {
            return (intptr_t)(-(int64_t)mag << 3);
        }
    }
    if (n == orig_n) {
        return bn;
    }
    // Trim bignum in-place in O(1) without allocating a second bignum
    uint64_t new_payload_size = 8 + (uint64_t)n * 4;
    uint64_t old_header = GET_OBJECT_HEADER(bn);
    uint64_t asid = old_header >> RECORD_ASID_SHIFT;
    SET_OBJECT_HEADER(bn, MAKE_HEADER(new_payload_size, TYPE_BIGNUM, asid));
    return bn;
}

intptr_t bignum_from_int64(int64_t val) {
    if (val == 0) return 0;
    int64_t sign = (val < 0) ? -1 : 1;
    uint64_t mag = (val < 0) ? -(uint64_t)val : (uint64_t)val;
    uint32_t limbs_buf[2];
    limbs_buf[0] = (uint32_t)(mag & 0xFFFFFFFF);
    limbs_buf[1] = (uint32_t)(mag >> 32);
    uint32_t n = (limbs_buf[1] != 0) ? 2 : 1;
    intptr_t bn = allocate_bignum(sign, n, 0);
    uint32_t* dst = bignum_limbs(bn);
    for (uint32_t i = 0; i < n; i++) dst[i] = limbs_buf[i];
    return bn;
}

int64_t bignum_to_int64(intptr_t bn) {
    if ((bn & HEAP_PTR_MASK) == 0) {
        return bn >> 3;
    }
    if (!is_bignum(bn)) return 0;
    uint32_t n = bignum_limb_count(bn);
    uint32_t* limbs = bignum_limbs(bn);
    uint64_t mag = 0;
    if (n > 0) mag |= (uint64_t)limbs[0];
    if (n > 1) mag |= ((uint64_t)limbs[1] << 32);
    return (bignum_sign(bn) < 0) ? -(int64_t)mag : (int64_t)mag;
}

int is_integer(intptr_t val) {
    return ((val & HEAP_PTR_MASK) == 0) || is_bignum(val);
}

intptr_t scheme_bignum_p(intptr_t x) {
    return SCHEME_BOOL_VAL(is_bignum(x));
}

intptr_t scheme_bignum_make(intptr_t sign_val, intptr_t limbs_val) {
    int64_t sign = sign_val >> 3;
    uint32_t n_limbs = (uint32_t)(limbs_val >> 3);
    return allocate_bignum(sign, n_limbs, 0);
}

intptr_t scheme_bignum_ref(intptr_t bn, intptr_t idx_val) {
    if (!is_bignum(bn)) {
        fprintf(stderr, "Error: %%bignum-ref expects a bignum\n");
        exit(1);
    }
    uint32_t idx = (uint32_t)(idx_val >> 3);
    if (idx >= bignum_limb_count(bn)) {
        fprintf(stderr, "Error: %%bignum-ref index out of bounds (idx %u, count %u)\n", idx, bignum_limb_count(bn));
        exit(1);
    }
    uint32_t val = bignum_limbs(bn)[idx];
    return (intptr_t)((int64_t)val << 3);
}

intptr_t scheme_bignum_set(intptr_t bn, intptr_t idx_val, intptr_t val_val) {
    if (!is_bignum(bn)) {
        fprintf(stderr, "Error: %%bignum-set! expects a bignum\n");
        exit(1);
    }
    uint32_t idx = (uint32_t)(idx_val >> 3);
    if (idx >= bignum_limb_count(bn)) {
        fprintf(stderr, "Error: %%bignum-set! index out of bounds (idx %u, count %u)\n", idx, bignum_limb_count(bn));
        exit(1);
    }
    uint32_t val = (uint32_t)((uint64_t)val_val >> 3);
    bignum_limbs(bn)[idx] = val;
    return 0;
}

intptr_t scheme_bignum_sign(intptr_t bn) {
    if (!is_bignum(bn)) return 0;
    return (intptr_t)(bignum_sign(bn) << 3);
}

intptr_t scheme_bignum_length(intptr_t bn) {
    if (!is_bignum(bn)) return 0;
    return (intptr_t)((int64_t)bignum_limb_count(bn) << 3);
}

intptr_t scheme_bignum_normalize(intptr_t bn) {
    if (!is_bignum(bn)) return bn;
    return bignum_normalize(bn);
}

#define BIGNUM_STACK_LIMBS 1024

static inline uint32_t* alloc_limbs(uint32_t count, uint32_t* stack_buf, uint32_t stack_cap) {
    if (count <= stack_cap) {
        return stack_buf;
    }
    uint32_t* buf = (uint32_t*)malloc(count * sizeof(uint32_t));
    if (!buf) {
        fprintf(stderr, "Fatal: Out of memory in bignum limb allocation!\n");
        exit(1);
    }
    return buf;
}

static inline void free_limbs(uint32_t* buf, uint32_t* stack_buf) {
    if (buf && buf != stack_buf) {
        free(buf);
    }
}

static void get_integer_limbs(intptr_t val, int64_t* out_sign, const uint32_t** out_limbs, uint32_t* out_n, uint32_t* fx_buf) {
    if ((val & 7) == 0) {
        int64_t v = (int64_t)val >> 3;
        if (v == 0) {
            *out_sign = 0;
            *out_n = 0;
            *out_limbs = fx_buf;
        } else if (v < 0) {
            *out_sign = -1;
            uint64_t abs_v = (uint64_t)(-v);
            fx_buf[0] = (uint32_t)(abs_v & 0xFFFFFFFFULL);
            fx_buf[1] = (uint32_t)(abs_v >> 32);
            *out_n = fx_buf[1] ? 2 : 1;
            *out_limbs = fx_buf;
        } else {
            *out_sign = 1;
            uint64_t abs_v = (uint64_t)v;
            fx_buf[0] = (uint32_t)(abs_v & 0xFFFFFFFFULL);
            fx_buf[1] = (uint32_t)(abs_v >> 32);
            *out_n = fx_buf[1] ? 2 : 1;
            *out_limbs = fx_buf;
        }
    } else if (is_bignum(val)) {
        *out_sign = bignum_sign(val);
        uint32_t count = bignum_limb_count(val);
        const uint32_t* src = bignum_limbs(val);
        while (count > 0 && src[count - 1] == 0) count--;
        *out_n = count;
        *out_limbs = src;
        if (count == 0) *out_sign = 0;
    } else {
        fprintf(stderr, "Fatal: non-integer passed to bignum arithmetic (0x%lx)\n", (unsigned long)val);
        exit(1);
    }
}

void bignum_print(intptr_t bn) {
    if (!is_bignum(bn)) return;
    if (bignum_sign(bn) < 0) {
        printf("-");
    }
    uint32_t n = bignum_limb_count(bn);
    if (n == 0) {
        printf("0");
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
        printf("0");
        if (rems != rems_stack) free(rems);
        return;
    }
    printf("%u", rems[rem_count - 1]);
    for (int i = rem_count - 2; i >= 0; i--) {
        printf("%09u", rems[i]);
    }
    if (rems != rems_stack) {
        free(rems);
    }
}

intptr_t scheme_bignum_abs(intptr_t bn) {
    if (!is_bignum(bn)) return bn;
    if (bignum_sign(bn) > 0) return bn;
    uint32_t n = bignum_limb_count(bn);
    intptr_t* prev_roots; int prev_count;
    gc_push_extra_roots(&bn, 1, &prev_roots, &prev_count);
    intptr_t res = allocate_bignum(1, n, 0);
    gc_pop_extra_roots(prev_roots, prev_count);
    uint32_t* src = bignum_limbs(bn);
    uint32_t* dst = bignum_limbs(res);
    for (uint32_t i = 0; i < n; i++) dst[i] = src[i];
    return res;
}

static int cmp_mag(const uint32_t* a, uint32_t na, const uint32_t* b, uint32_t nb) {
    if (na != nb) return (na < nb) ? -1 : 1;
    for (int i = (int)na - 1; i >= 0; i--) {
        if (a[i] != b[i]) return (a[i] < b[i]) ? -1 : 1;
    }
    return 0;
}

static int bignum_cmp(intptr_t x, intptr_t y) {
    if (x == y) return 0;
    if (is_flonum(x) || is_flonum(y)) {
        double dx = to_double(x);
        double dy = to_double(y);
        return (dx < dy) ? -1 : ((dx > dy) ? 1 : 0);
    }
    int is_fx_x = ((x & 7) == 0);
    int is_fx_y = ((y & 7) == 0);
    if (is_fx_x && is_fx_y) {
        int64_t vx = (int64_t)x >> 3;
        int64_t vy = (int64_t)y >> 3;
        return (vx < vy) ? -1 : 1;
    }

    int64_t sx, sy;
    uint32_t nx, ny;
    const uint32_t *lx, *ly;
    uint32_t fx_x[2], fx_y[2];
    get_integer_limbs(x, &sx, &lx, &nx, fx_x);
    get_integer_limbs(y, &sy, &ly, &ny, fx_y);

    if (sx != sy) {
        return (sx < sy) ? -1 : 1;
    }
    if (sx == 0) return 0;

    int mag = cmp_mag(lx, nx, ly, ny);
    return (sx > 0) ? mag : -mag;
}

intptr_t scheme_bin_eq(intptr_t x, intptr_t y) {
    return SCHEME_BOOL_VAL(bignum_cmp(x, y) == 0);
}

intptr_t scheme_bin_lt(intptr_t x, intptr_t y) {
    return SCHEME_BOOL_VAL(bignum_cmp(x, y) < 0);
}

intptr_t scheme_bin_gt(intptr_t x, intptr_t y) {
    return SCHEME_BOOL_VAL(bignum_cmp(x, y) > 0);
}

intptr_t scheme_bin_le(intptr_t x, intptr_t y) {
    return SCHEME_BOOL_VAL(bignum_cmp(x, y) <= 0);
}

intptr_t scheme_bin_ge(intptr_t x, intptr_t y) {
    return SCHEME_BOOL_VAL(bignum_cmp(x, y) >= 0);
}

static uint32_t add_limbs(const uint32_t* a, uint32_t na, const uint32_t* b, uint32_t nb, uint32_t* res) {
    uint32_t max_n = (na > nb) ? na : nb;
    uint64_t carry = 0;
    for (uint32_t i = 0; i < max_n; i++) {
        uint64_t va = (i < na) ? a[i] : 0;
        uint64_t vb = (i < nb) ? b[i] : 0;
        uint64_t sum = va + vb + carry;
        res[i] = (uint32_t)(sum & 0xFFFFFFFFULL);
        carry = sum >> 32;
    }
    if (carry) {
        res[max_n++] = (uint32_t)carry;
    }
    return max_n;
}

static uint32_t sub_limbs(const uint32_t* a, uint32_t na, const uint32_t* b, uint32_t nb, uint32_t* res) {
    int64_t borrow = 0;
    for (uint32_t i = 0; i < na; i++) {
        int64_t va = a[i];
        int64_t vb = (i < nb) ? b[i] : 0;
        int64_t diff = va - vb - borrow;
        if (diff < 0) {
            diff += 0x100000000LL;
            borrow = 1;
        } else {
            borrow = 0;
        }
        res[i] = (uint32_t)diff;
    }
    uint32_t n = na;
    while (n > 0 && res[n - 1] == 0) {
        n--;
    }
    return n;
}

intptr_t scheme_bin_add(intptr_t x, intptr_t y) {
    if (is_flonum(x) || is_flonum(y)) {
        return allocate_flonum(to_double(x) + to_double(y), 0);
    }
    int64_t sx, sy;
    uint32_t nx, ny, nres;
    const uint32_t *lx, *ly;
    uint32_t fx_x[2], fx_y[2];
    get_integer_limbs(x, &sx, &lx, &nx, fx_x);
    get_integer_limbs(y, &sy, &ly, &ny, fx_y);

    if (sx == 0) return y;
    if (sy == 0) return x;

    uint32_t max_res = ((nx > ny) ? nx : ny) + 1;
    uint32_t lres_stack[BIGNUM_STACK_LIMBS];
    uint32_t* lres = alloc_limbs(max_res, lres_stack, BIGNUM_STACK_LIMBS);

    int64_t sres = 1;
    if (sx == sy) {
        sres = sx;
        nres = add_limbs(lx, nx, ly, ny, lres);
    } else {
        int c = cmp_mag(lx, nx, ly, ny);
        if (c == 0) {
            free_limbs(lres, lres_stack);
            return 0;
        }
        if (c > 0) {
            sres = sx;
            nres = sub_limbs(lx, nx, ly, ny, lres);
        } else {
            sres = sy;
            nres = sub_limbs(ly, ny, lx, nx, lres);
        }
    }
    intptr_t bn = allocate_bignum(sres, nres ? nres : 1, 0);
    uint32_t* dst = bignum_limbs(bn);
    for (uint32_t i = 0; i < nres; i++) dst[i] = lres[i];
    if (nres == 0) dst[0] = 0;
    free_limbs(lres, lres_stack);
    return bignum_normalize(bn);
}

intptr_t scheme_bin_sub(intptr_t x, intptr_t y) {
    if (is_flonum(x) || is_flonum(y)) {
        return allocate_flonum(to_double(x) - to_double(y), 0);
    }
    int64_t sx, sy;
    uint32_t nx, ny, nres;
    const uint32_t *lx, *ly;
    uint32_t fx_x[2], fx_y[2];
    get_integer_limbs(x, &sx, &lx, &nx, fx_x);
    get_integer_limbs(y, &sy, &ly, &ny, fx_y);

    sy = -sy;

    if (sx == 0) {
        if (sy == 0) return 0;
        intptr_t* prev_roots; int prev_count;
        gc_push_extra_roots(&y, 1, &prev_roots, &prev_count);
        intptr_t bn = allocate_bignum(sy, ny ? ny : 1, 0);
        gc_pop_extra_roots(prev_roots, prev_count);
        get_integer_limbs(y, &sy, &ly, &ny, fx_y);
        sy = -sy;
        uint32_t* dst = bignum_limbs(bn);
        for (uint32_t i = 0; i < ny; i++) dst[i] = ly[i];
        if (ny == 0) dst[0] = 0;
        return bignum_normalize(bn);
    }
    if (sy == 0) return x;

    uint32_t max_res = ((nx > ny) ? nx : ny) + 1;
    uint32_t lres_stack[BIGNUM_STACK_LIMBS];
    uint32_t* lres = alloc_limbs(max_res, lres_stack, BIGNUM_STACK_LIMBS);

    int64_t sres = 1;
    if (sx == sy) {
        sres = sx;
        nres = add_limbs(lx, nx, ly, ny, lres);
    } else {
        int c = cmp_mag(lx, nx, ly, ny);
        if (c == 0) {
            free_limbs(lres, lres_stack);
            return 0;
        }
        if (c > 0) {
            sres = sx;
            nres = sub_limbs(lx, nx, ly, ny, lres);
        } else {
            sres = sy;
            nres = sub_limbs(ly, ny, lx, nx, lres);
        }
    }
    intptr_t bn = allocate_bignum(sres, nres ? nres : 1, 0);
    uint32_t* dst = bignum_limbs(bn);
    for (uint32_t i = 0; i < nres; i++) dst[i] = lres[i];
    if (nres == 0) dst[0] = 0;
    free_limbs(lres, lres_stack);
    return bignum_normalize(bn);
}

static uint32_t mul_limbs(const uint32_t* a, uint32_t na, const uint32_t* b, uint32_t nb, uint32_t* res) {
    for (uint32_t i = 0; i < na + nb; i++) res[i] = 0;
    for (uint32_t i = 0; i < na; i++) {
        uint64_t carry = 0;
        for (uint32_t j = 0; j < nb; j++) {
            uint64_t cur = (uint64_t)res[i + j] + (uint64_t)a[i] * (uint64_t)b[j] + carry;
            res[i + j] = (uint32_t)(cur & 0xFFFFFFFFULL);
            carry = cur >> 32;
        }
        res[i + nb] = (uint32_t)carry;
    }
    uint32_t n = na + nb;
    while (n > 0 && res[n - 1] == 0) {
        n--;
    }
    return n;
}

intptr_t scheme_bin_mul(intptr_t x, intptr_t y) {
    if (is_flonum(x) || is_flonum(y)) {
        return allocate_flonum(to_double(x) * to_double(y), 0);
    }
    int64_t sx, sy;
    uint32_t nx, ny, nres;
    const uint32_t *lx, *ly;
    uint32_t fx_x[2], fx_y[2];
    get_integer_limbs(x, &sx, &lx, &nx, fx_x);
    get_integer_limbs(y, &sy, &ly, &ny, fx_y);

    if (sx == 0 || sy == 0) return 0;

    uint32_t max_res = nx + ny;
    uint32_t lres_stack[2 * BIGNUM_STACK_LIMBS];
    uint32_t* lres = alloc_limbs(max_res, lres_stack, 2 * BIGNUM_STACK_LIMBS);

    int64_t sres = (sx == sy) ? 1 : -1;
    nres = mul_limbs(lx, nx, ly, ny, lres);

    intptr_t bn = allocate_bignum(sres, nres ? nres : 1, 0);
    uint32_t* dst = bignum_limbs(bn);
    for (uint32_t i = 0; i < nres; i++) dst[i] = lres[i];
    if (nres == 0) dst[0] = 0;
    free_limbs(lres, lres_stack);
    return bignum_normalize(bn);
}

static void div_mod_limbs(const uint32_t* a, uint32_t na, const uint32_t* b, uint32_t nb,
                          uint32_t* q, uint32_t* nq_out, uint32_t* r, uint32_t* nr_out) {
    while (na > 0 && a[na - 1] == 0) na--;
    while (nb > 0 && b[nb - 1] == 0) nb--;
    if (nb == 0) {
        fprintf(stderr, "Error: division by zero in div_mod_limbs\n");
        exit(1);
    }
    if (na < nb || cmp_mag(a, na, b, nb) < 0) {
        *nq_out = 0;
        for (uint32_t i = 0; i < na; i++) r[i] = a[i];
        *nr_out = na;
        return;
    }
    if (nb == 1) {
        uint64_t divisor = b[0];
        uint64_t rem = 0;
        for (int i = (int)na - 1; i >= 0; i--) {
            uint64_t cur = (rem << 32) | a[i];
            q[i] = (uint32_t)(cur / divisor);
            rem = cur % divisor;
        }
        uint32_t nq = na;
        while (nq > 0 && q[nq - 1] == 0) nq--;
        *nq_out = nq;
        if (rem == 0) {
            *nr_out = 0;
        } else {
            r[0] = (uint32_t)rem;
            *nr_out = 1;
        }
        return;
    }

    // Multi-limb division (Knuth Algorithm D)
    int shift = __builtin_clz(b[nb - 1]);
    uint32_t vn_stack[BIGNUM_STACK_LIMBS];
    uint32_t* vn = alloc_limbs(nb, vn_stack, BIGNUM_STACK_LIMBS);
    uint32_t un_stack[2 * BIGNUM_STACK_LIMBS];
    uint32_t* un = alloc_limbs(na + 2, un_stack, 2 * BIGNUM_STACK_LIMBS);
    memset(un, 0, (na + 2) * sizeof(uint32_t));

    // Shift b left by shift
    if (shift == 0) {
        for (uint32_t i = 0; i < nb; i++) vn[i] = b[i];
    } else {
        uint32_t carry = 0;
        for (uint32_t i = 0; i < nb; i++) {
            vn[i] = (b[i] << shift) | carry;
            carry = b[i] >> (32 - shift);
        }
    }

    // Shift a left by shift
    if (shift == 0) {
        for (uint32_t i = 0; i < na; i++) un[i] = a[i];
        un[na] = 0;
    } else {
        uint32_t carry = 0;
        for (uint32_t i = 0; i < na; i++) {
            un[i] = (a[i] << shift) | carry;
            carry = a[i] >> (32 - shift);
        }
        un[na] = carry;
    }

    uint32_t m = na - nb;
    for (int j = (int)m; j >= 0; j--) {
        uint64_t num = ((uint64_t)un[j + nb] << 32) | un[j + nb - 1];
        uint64_t v_top = vn[nb - 1];
        uint64_t q_hat = num / v_top;
        uint64_t r_hat = num % v_top;

        while (q_hat >= 0x100000000ULL || (q_hat * vn[nb - 2] > ((r_hat << 32) | un[j + nb - 2]))) {
            q_hat--;
            r_hat += v_top;
            if (r_hat >= 0x100000000ULL) break;
        }

        // Multiply and subtract: un[j..j+nb] -= q_hat * vn[0..nb-1]
        uint64_t borrow = 0;
        for (uint32_t i = 0; i < nb; i++) {
            uint64_t p = q_hat * (uint64_t)vn[i] + borrow;
            uint32_t p_low = (uint32_t)p;
            borrow = p >> 32;
            if (un[j + i] < p_low) {
                borrow++;
            }
            un[j + i] -= p_low;
        }
        if (un[j + nb] < borrow) {
            un[j + nb] -= (uint32_t)borrow;
            // Add back
            q_hat--;
            uint64_t carry = 0;
            for (uint32_t i = 0; i < nb; i++) {
                uint64_t sum = (uint64_t)un[j + i] + (uint64_t)vn[i] + carry;
                un[j + i] = (uint32_t)sum;
                carry = sum >> 32;
            }
            un[j + nb] += (uint32_t)carry;
        } else {
            un[j + nb] -= (uint32_t)borrow;
        }
        q[j] = (uint32_t)q_hat;
    }

    uint32_t nq = m + 1;
    while (nq > 0 && q[nq - 1] == 0) nq--;
    *nq_out = nq;

    // Unnormalize remainder
    if (shift == 0) {
        for (uint32_t i = 0; i < nb; i++) r[i] = un[i];
    } else {
        for (uint32_t i = 0; i < nb; i++) {
            r[i] = (un[i] >> shift) | (un[i + 1] << (32 - shift));
        }
    }
    uint32_t nr = nb;
    while (nr > 0 && r[nr - 1] == 0) nr--;
    *nr_out = nr;

    free_limbs(vn, vn_stack);
    free_limbs(un, un_stack);
}

intptr_t bignum_quotient(intptr_t x, intptr_t y) {
    int64_t sx, sy;
    uint32_t nx, ny, nq, nr;
    const uint32_t *lx, *ly;
    uint32_t fx_x[2], fx_y[2];
    get_integer_limbs(x, &sx, &lx, &nx, fx_x);
    get_integer_limbs(y, &sy, &ly, &ny, fx_y);

    if (sy == 0) {
        fprintf(stderr, "Error: division by zero in quotient\n");
        exit(1);
    }
    if (sx == 0) return 0;

    uint32_t max_q = (nx >= ny) ? (nx - ny + 1) : 1;
    uint32_t max_r = ny;
    uint32_t lq_stack[BIGNUM_STACK_LIMBS], lr_stack[BIGNUM_STACK_LIMBS];
    uint32_t* lq = alloc_limbs(max_q, lq_stack, BIGNUM_STACK_LIMBS);
    uint32_t* lr = alloc_limbs(max_r, lr_stack, BIGNUM_STACK_LIMBS);

    div_mod_limbs(lx, nx, ly, ny, lq, &nq, lr, &nr);

    intptr_t res = 0;
    if (nq > 0) {
        int64_t sq = (sx == sy) ? 1 : -1;
        intptr_t bn = allocate_bignum(sq, nq, 0);
        uint32_t* dst = bignum_limbs(bn);
        for (uint32_t i = 0; i < nq; i++) dst[i] = lq[i];
        res = bignum_normalize(bn);
    }
    free_limbs(lq, lq_stack);
    free_limbs(lr, lr_stack);
    return res;
}

intptr_t bignum_remainder(intptr_t x, intptr_t y) {
    int64_t sx, sy;
    uint32_t nx, ny, nq, nr;
    const uint32_t *lx, *ly;
    uint32_t fx_x[2], fx_y[2];
    get_integer_limbs(x, &sx, &lx, &nx, fx_x);
    get_integer_limbs(y, &sy, &ly, &ny, fx_y);

    if (sy == 0) {
        fprintf(stderr, "Error: division by zero in remainder\n");
        exit(1);
    }
    if (sx == 0) return 0;

    uint32_t max_q = (nx >= ny) ? (nx - ny + 1) : 1;
    uint32_t max_r = ny;
    uint32_t lq_stack[BIGNUM_STACK_LIMBS], lr_stack[BIGNUM_STACK_LIMBS];
    uint32_t* lq = alloc_limbs(max_q, lq_stack, BIGNUM_STACK_LIMBS);
    uint32_t* lr = alloc_limbs(max_r, lr_stack, BIGNUM_STACK_LIMBS);

    div_mod_limbs(lx, nx, ly, ny, lq, &nq, lr, &nr);

    intptr_t res = 0;
    if (nr > 0) {
        intptr_t bn = allocate_bignum(sx, nr, 0);
        uint32_t* dst = bignum_limbs(bn);
        for (uint32_t i = 0; i < nr; i++) dst[i] = lr[i];
        res = bignum_normalize(bn);
    }
    free_limbs(lq, lq_stack);
    free_limbs(lr, lr_stack);
    return res;
}

intptr_t bignum_modulo(intptr_t x, intptr_t y) {
    intptr_t* prev_roots; int prev_count;
    gc_push_extra_roots(&y, 1, &prev_roots, &prev_count);
    intptr_t rem = bignum_remainder(x, y);
    gc_pop_extra_roots(prev_roots, prev_count);
    if (rem == 0) return 0;

    int64_t sx = (is_bignum(rem) ? bignum_sign(rem) : (((int64_t)rem < 0) ? -1 : 1));
    int64_t sy = (is_bignum(y) ? bignum_sign(y) : (((int64_t)y < 0) ? -1 : 1));
    if (sx != sy) {
        return scheme_bin_add(rem, y);
    }
    return rem;
}



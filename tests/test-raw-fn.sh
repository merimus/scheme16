#!/usr/bin/env bash
set -euo pipefail

COMPILER="${COMPILER:-build/stage-dev}"
CLANG="${CC:-clang-19}"
OUT_DIR="build/raw_fn_test"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/raw"

echo "=== Testing BKL-Free Native (declare (raw-fn)) ABI ($COMPILER) ==="

# 1. Library A: pure (raw-fn) exports & define-kernel-struct with atomics
cat << 'EOF' > "$OUT_DIR/raw/mod_a.sld"
(define-library (raw mod-a)
  (export raw-fib-sum
          raw-divmod-mix
          node-slot-size
          node-slot-array-ref
          node-slot-count-atomic-load
          node-slot-count-atomic-store!
          node-slot-count-atomic-fetch-add!
          node-slot-count-atomic-cas!
          node-slot-delta-atomic-load
          node-slot-delta-atomic-store!
          node-slot-delta-atomic-fetch-add!
          node-slot-delta-atomic-cas!
          node-slot-val-atomic-load
          node-slot-val-atomic-store!
          node-slot-val-atomic-fetch-add!
          node-slot-val-atomic-cas!
          node-slot-step!)
  (begin
    (define-kernel-struct node-slot
      (count u32)
      (delta i32)
      (val u64))

    (define (raw-fib-sum n)
      (declare (raw-fn))
      (let loop ((i 0) (a 0) (b 1) (sum 0))
        (if (< i n)
            (loop (+ i 1) b (+ a b) (+ sum a))
            sum)))

    (define (raw-divmod-mix x d)
      (declare (raw-fn))
      (let ((q (quotient x d))
            (r (remainder x d))
            (m (modulo (- 0 x) d)))
        (+ (* q 100) (+ (* r 10) m))))

    (define (node-slot-step! base idx delta)
      (declare (raw-fn))
      (let* ((entry (node-slot-array-ref base idx))
             (old-c (node-slot-count-atomic-fetch-add! entry 1))
             (old-d (node-slot-delta-atomic-fetch-add! entry delta)))
        (node-slot-count-atomic-cas! entry (+ old-c 1) (+ old-c 2))
        (+ old-c old-d)))
    ))
EOF

# 2. Library B: freestanding C entry points + cross-module (raw-fn) calls (ZERO Scheme runtime linked!)
cat << 'EOF' > "$OUT_DIR/raw/mod_b.sld"
(define-library (raw mod-b)
  (export c_raw_compute c_raw_struct_ops)
  (import (raw mod-a))
  (begin
    (define (local-raw-helper x y)
      (declare (raw-fn))
      (+ (raw-fib-sum x) y))

    (define-c-export (c_raw_compute (n i32) (d i32)) -> i64
      (declare (raw-fn))
      (+ (local-raw-helper n 7) (raw-divmod-mix 23 d)))

    (define-c-export (c_raw_struct_ops (base ptr) (idx i32) (delta i32)) -> i64
      (declare (raw-fn))
      (let* ((e (node-slot-array-ref base idx))
             (r1 (node-slot-step! base idx delta))
             (s32 (raw-ptr-read-s32 e 4))
             (old-u (node-slot-val-atomic-fetch-add! e 12)))
        (+ r1 (+ s32 (ptr->fixnum old-u)))))
    ))
EOF

# 3. Non-library program importing (raw mod-a)
cat << 'EOF' > "$OUT_DIR/raw_prog.scm"
(import (raw mod-a))
(define-c-export (prog_raw_fib (n i32)) -> i64
  (declare (raw-fn))
  (raw-fib-sum n))
EOF

echo "[1/4] Compiling standalone freestanding (raw-fn) modules to .s and .o..."
"$COMPILER" --freestanding --no-simd -L "raw=$OUT_DIR" --compile-lib "$OUT_DIR/raw/mod_a.sld" \
  -i "$OUT_DIR/raw_mod_a.s16i" -S "$OUT_DIR/raw_mod_a.s"
"$COMPILER" --freestanding --no-simd -L "raw=$OUT_DIR" --compile-lib "$OUT_DIR/raw/mod_a.sld" \
  -i "$OUT_DIR/raw_mod_a.s16i" --emit-obj "$OUT_DIR/raw_mod_a.o"

"$COMPILER" --freestanding --no-simd -L "raw=$OUT_DIR" --use-lib "$OUT_DIR/raw_mod_a.s16i" \
  --compile-lib "$OUT_DIR/raw/mod_b.sld" -i "$OUT_DIR/raw_mod_b.s16i" -S "$OUT_DIR/raw_mod_b.s"
"$COMPILER" --freestanding --no-simd -L "raw=$OUT_DIR" --use-lib "$OUT_DIR/raw_mod_a.s16i" \
  --compile-lib "$OUT_DIR/raw/mod_b.sld" -i "$OUT_DIR/raw_mod_b.s16i" --emit-obj "$OUT_DIR/raw_mod_b.o"

"$COMPILER" --freestanding --no-simd -L "raw=$OUT_DIR" --use-lib "$OUT_DIR/raw_mod_a.s16i" \
  "$OUT_DIR/raw_prog.scm" -S "$OUT_DIR/raw_prog.s"
"$COMPILER" --freestanding --no-simd -L "raw=$OUT_DIR" --use-lib "$OUT_DIR/raw_mod_a.s16i" \
  "$OUT_DIR/raw_prog.scm" --emit-obj "$OUT_DIR/raw_prog.o"

echo "[2/4] Verifying assembly hygiene (S16R_ exported, zero BKL/GC/slow-path/xmm dependencies)..."
grep -q "\.globl S16R_" "$OUT_DIR/raw_mod_a.s" || { echo "FAIL: missing .globl S16R_ export in raw_mod_a.s"; exit 1; }
grep -q "\.globl c_raw_compute" "$OUT_DIR/raw_mod_b.s" || { echo "FAIL: missing .globl c_raw_compute in raw_mod_b.s"; exit 1; }
grep -q "\.globl S16R_prog__raw__fib" "$OUT_DIR/raw_prog.s" || { echo "FAIL: missing .globl S16R_prog__raw__fib in raw_prog.s"; exit 1; }
for sym in gc_pending in_c_runtime current_thread_descriptor scheme_bin_ scheme_quotient scheme_remainder scheme_modulo scheme_collect_garbage %xmm; do
  if grep -q "$sym" "$OUT_DIR/raw_mod_a.s" "$OUT_DIR/raw_mod_b.s" "$OUT_DIR/raw_prog.s"; then
    echo "FAIL: forbidden symbol/register '$sym' found in raw-fn assembly!"
    grep -n "$sym" "$OUT_DIR/raw_mod_a.s" "$OUT_DIR/raw_mod_b.s" "$OUT_DIR/raw_prog.s"
    exit 1
  fi
done
# Verify zero nursery register (%r14/%r15) touches inside raw_mod_a.s, raw_mod_b.s, or outside scheme_entry in raw_prog.s
if grep -qE '%r1[45]\b' "$OUT_DIR/raw_mod_a.s" "$OUT_DIR/raw_mod_b.s" || sed -n '/^\.Lend_scheme_entry:/,$p' "$OUT_DIR/raw_prog.s" | grep -qE '%r1[45]\b'; then
  echo "FAIL: forbidden nursery register %r14/%r15 found in raw-fn code!"
  exit 1
fi
echo "  [OK] Zero BKL/GC/slow-path/xmm/nursery-reg symbols emitted in raw-fn modules."

echo "[3/4] Linking C driver + raw-fn .o modules WITHOUT ANY Scheme runtime and running..."
cat << 'EOF' > "$OUT_DIR/driver.c"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

extern int64_t c_raw_compute(int32_t n, int32_t d);
extern int64_t c_raw_struct_ops(void *base, int32_t idx, int32_t delta);

struct node_slot {
    uint32_t count;
    int32_t delta;
    uint64_t val;
};

static int64_t call_compute_with_poison(int32_t n, int32_t d, uint64_t *out14, uint64_t *out15) {
    int64_t ret;
    uint64_t r14_after, r15_after;
    __asm__ volatile(
        "pushq %%r14\n\t"
        "pushq %%r15\n\t"
        "movabsq $0x1111222233334444, %%r14\n\t"
        "movabsq $0x5555666677778888, %%r15\n\t"
        "call c_raw_compute\n\t"
        "movq %%r14, %%r8\n\t"
        "movq %%r15, %%r9\n\t"
        "popq %%r15\n\t"
        "popq %%r14\n\t"
        "movq %%r8, %1\n\t"
        "movq %%r9, %2\n\t"
        : "=a"(ret), "=r"(r14_after), "=r"(r15_after)
        : "D"((int64_t)n), "S"((int64_t)d)
        : "rcx", "rdx", "r8", "r9", "r10", "r11", "memory", "cc");
    *out14 = r14_after;
    *out15 = r15_after;
    return ret;
}

static int64_t call_struct_with_poison(void *base, int32_t idx, int32_t delta, uint64_t *out14, uint64_t *out15) {
    int64_t ret;
    uint64_t r14_after, r15_after;
    __asm__ volatile(
        "pushq %%r14\n\t"
        "pushq %%r15\n\t"
        "movabsq $0x1111222233334444, %%r14\n\t"
        "movabsq $0x5555666677778888, %%r15\n\t"
        "call c_raw_struct_ops\n\t"
        "movq %%r14, %%r8\n\t"
        "movq %%r15, %%r9\n\t"
        "popq %%r15\n\t"
        "popq %%r14\n\t"
        "movq %%r8, %1\n\t"
        "movq %%r9, %2\n\t"
        : "=a"(ret), "=r"(r14_after), "=r"(r15_after)
        : "D"(base), "S"((int64_t)idx), "d"((int64_t)delta)
        : "rcx", "r8", "r9", "r10", "r11", "memory", "cc");
    *out14 = r14_after;
    *out15 = r15_after;
    return ret;
}

int main(void) {
    uint64_t after14 = 0, after15 = 0;
    int64_t c = call_compute_with_poison(7, 5, &after14, &after15);
    /* fib_sum(7) = 0+1+1+2+3+5+8 = 20; +7 = 27
       divmod_mix(23, 5): q=4, r=3, m=modulo(-23,5)=2 -> 400+30+2 = 432
       total = 459 */
    if (c != 459 || after14 != 0x1111222233334444ULL || after15 != 0x5555666677778888ULL) {
        fprintf(stderr, "FAIL c_raw_compute: got %lld expected 459 r14=%#llx r15=%#llx\n",
                (long long)c, (unsigned long long)after14, (unsigned long long)after15);
        return 1;
    }

    struct node_slot slots[4] = {0};
    slots[2].count = 10;
    slots[2].delta = -20;
    slots[2].val   = 100;

    int64_t s = call_struct_with_poison(slots, 2, -5, &after14, &after15);
    /* old_c = 10, count -> 11 -> cas(11, 12) -> 12;
       old_d = -20, delta -> -25;
       node_slot_step returns 10 + (-20) = -10;
       s32 = -25;
       old_u = 100, val -> 112;
       total = -10 + (-25) + 100 = 65 */
    if (s != 65 || slots[2].count != 12 || slots[2].delta != -25 || slots[2].val != 112) {
        fprintf(stderr, "FAIL c_raw_struct_ops: s=%lld count=%u delta=%d val=%llu\n",
                (long long)s, slots[2].count, slots[2].delta, (unsigned long long)slots[2].val);
        return 1;
    }

    if (after14 != 0x1111222233334444ULL || after15 != 0x5555666677778888ULL) {
        fprintf(stderr, "FAIL nursery reg clobbered: r14=%#llx r15=%#llx\n",
                (unsigned long long)after14, (unsigned long long)after15);
        return 1;
    }

    printf("ALL RAW-FN RUNTIME & REGISTER PRESERVATION CHECKS PASSED!\n");
    return 0;
}
EOF

"$CLANG" -O2 -no-pie \
  "$OUT_DIR/driver.c" "$OUT_DIR/raw_mod_a.o" "$OUT_DIR/raw_mod_b.o" -o "$OUT_DIR/raw_fn_runner"
"$OUT_DIR/raw_fn_runner"

echo "[4/4] Testing compile-time RAW-FN VIOLATION rejections..."
check_reject() {
  local name="$1"
  local code="$2"
  printf '%s\n' "$code" > "$OUT_DIR/neg_${name}.scm"
  if "$COMPILER" --freestanding --no-simd "$OUT_DIR/neg_${name}.scm" -o "$OUT_DIR/neg_${name}.o" > "$OUT_DIR/neg_${name}.out" 2> "$OUT_DIR/neg_${name}.err"; then
    echo "FAIL: negative test '$name' compiled unexpectedly!"
    exit 1
  fi
  if ! grep -q "RAW-FN VIOLATION" "$OUT_DIR/neg_${name}.err"; then
    echo "FAIL: negative test '$name' failed without RAW-FN VIOLATION diagnostic:"
    cat "$OUT_DIR/neg_${name}.err"
    exit 1
  fi
  echo "  [OK] rejected '$name': $(grep -m1 'RAW-FN VIOLATION' "$OUT_DIR/neg_${name}.err")"
}

check_reject "cons" '(define (bad x) (declare (raw-fn)) (cons x 1)) (bad 2)'
check_reject "local_set" '(define (bad x) (declare (raw-fn)) (let ((y x)) (set! y (+ y 1)) y)) (bad 2)'
check_reject "global_set" '(define g 0) (define (bad x) (declare (raw-fn)) (set! g x) g) (bad 2)'
check_reject "escaping_closure" '(define (bad x) (declare (raw-fn)) (lambda (y) (+ x y))) (bad 2)'
check_reject "variadic_rest" '(define (bad x . rest) (declare (raw-fn)) x) (bad 1 2)'
check_reject "non_leaf_foreign" '(define (bad x) (declare (raw-fn)) (%foreign-call "puts" (quote (int)) (quote int) x)) (bad 1)'
check_reject "allow_alloc" '(define (bad x) (declare (raw-fn)) (allow-alloc x)) (bad 1)'
check_reject "non_raw_callee" '(define (helper x) (+ x 1)) (define (bad x) (declare (raw-fn)) (helper x)) (bad 1)'

echo "=== All (declare (raw-fn)) ABI & Validation Tests PASSED! ==="

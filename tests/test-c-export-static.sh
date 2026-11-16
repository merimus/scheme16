#!/usr/bin/env bash
set -euo pipefail

echo "=== Running --feature, Static Buffers/Incbins, static-symbol-addr & Typed define-c-export Tests ==="

COMPILER="${COMPILER:-./build/stage-dev}"
CC="${CC:-clang-19}"
RUNTIME_OBJ="${RUNTIME_OBJ:-build/runtime_standalone.o}"
STDLIB="${STDLIB:-build/stdlib/libscheme16_stdlib.a}"

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

# Create binary payload with exact non-zero bytes including NULs and high bytes
python3 - "$TMPDIR/payload.bin" <<'PY'
import sys
data = bytes([(i * 37 + 13) & 0xff for i in range(137)])
data = data[:10] + b"\x00\x00\xff\xfe\x7f\x80" + data[16:]
with open(sys.argv[1], "wb") as f:
    f.write(data)
PY

# C test driver exercising typed define-c-export, callbacks, nested FFI, GC, >6 params, static buffers, static-symbol-addr
cat > "$TMPDIR/helpers.c" <<'EOF'
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdbool.h>
#include <string.h>

extern void* c_get_bss_buf(void);
extern void* c_get_data_buf(void);
extern void* c_get_ro_buf(void);
extern size_t c_get_incbin_len(void);
extern void* c_get_incbin_start(void);
extern void* c_get_incbin_one(void);
extern void* c_get_ext_sym(void);
extern int32_t c_check_feature_val(void);

extern int8_t s16_id_i8(int8_t v);
extern uint8_t s16_id_u8(uint8_t v);
extern int16_t s16_id_i16(int16_t v);
extern uint16_t s16_id_u16(uint16_t v);
extern int32_t s16_id_i32(int32_t v);
extern uint32_t s16_id_u32(uint32_t v);
extern int64_t s16_id_i64(int64_t v);
extern size_t s16_id_size_t(size_t v);
extern uint64_t s16_id_u64(uint64_t v);
extern void* s16_ptr_offset(void* p, int64_t off);
extern bool s16_negate_bool(bool b);
extern void* s16_make_pair_obj(int64_t a, int64_t b);
extern int64_t s16_sum_pair_obj(void* pair_obj);
extern void s16_void_bump(uint64_t* counter_ptr);

extern uint64_t s16_u64_alloc_gc(uint64_t u, int64_t iters);
extern int64_t s16_noalloc_sum8(int8_t a, uint8_t b, int16_t c, uint16_t d,
                                int32_t e, uint32_t f, int64_t g, size_t h);
extern uint64_t s16_alloc_raw_mix9(void* p, int8_t a, uint8_t b, int16_t c,
                                   uint16_t d, int32_t e, uint32_t f, uint64_t g, bool h);
extern int64_t s16_nested_outer(int64_t depth, int64_t acc);

extern int32_t s16_lib_fn(int32_t a, int32_t b);
extern size_t s16_lib_inc_size(void);

uint64_t g_c_magic_table[4] = {
    0x1122334455667788ULL,
    0x99aabbccddeeff00ULL,
    0xdeadbeefcafebabeULL,
    0x0102030405060708ULL
};

int64_t c_mid_callback(int64_t depth, int64_t acc) {
    if (depth <= 0) {
        /* Allocate via Scheme and stress u64=1 inside nested FFI */
        uint64_t ures = s16_u64_alloc_gc(1ULL, 500);
        if (ures != 43ULL) {
            fprintf(stderr, "FAIL: nested s16_u64_alloc_gc(1, 500) = %llu\n", (unsigned long long)ures);
            exit(1);
        }
        return acc + (int64_t)ures;
    }
    return s16_nested_outer(depth - 1, acc + 10);
}

int c_run_all_tests(int expect_feature) {
    /* 1. Static buffers alignment and usability */
    uintptr_t bss_addr = (uintptr_t)c_get_bss_buf();
    uintptr_t data_addr = (uintptr_t)c_get_data_buf();
    uintptr_t ro_addr = (uintptr_t)c_get_ro_buf();
    if ((bss_addr & 4095) != 0) {
        fprintf(stderr, "FAIL: bss_buf not 4096-aligned: 0x%llx\n", (unsigned long long)bss_addr);
        return 1;
    }
    if ((data_addr & 4095) != 0) {
        fprintf(stderr, "FAIL: data_buf not 4096-aligned: 0x%llx\n", (unsigned long long)data_addr);
        return 1;
    }
    if ((ro_addr & 63) != 0) {
        fprintf(stderr, "FAIL: ro_buf not 64-aligned: 0x%llx\n", (unsigned long long)ro_addr);
        return 1;
    }
    volatile uint8_t* bp = (volatile uint8_t*)bss_addr;
    for (int i = 0; i < 4096; i++) {
        if (bp[i] != 0) {
            fprintf(stderr, "FAIL: bss_buf[%d] not zero-initialized (%u)\n", i, bp[i]);
            return 1;
        }
    }
    bp[0] = 0x5a;
    bp[4095] = 0xa5;
    volatile uint8_t* dp = (volatile uint8_t*)data_addr;
    dp[0] = 0x33;

    /* 2. define-static-incbin 1-name and 2-name */
    size_t inc_len = c_get_incbin_len();
    const uint8_t* inc_p = (const uint8_t*)c_get_incbin_start();
    const uint8_t* inc1_p = (const uint8_t*)c_get_incbin_one();
    if (((uintptr_t)inc_p & 4095) != 0) {
        fprintf(stderr, "FAIL: 2-name incbin not 4096-aligned: 0x%llx\n", (unsigned long long)(uintptr_t)inc_p);
        return 1;
    }
    if (((uintptr_t)inc1_p & 15) != 0) {
        fprintf(stderr, "FAIL: 1-name incbin not 16-aligned: 0x%llx\n", (unsigned long long)(uintptr_t)inc1_p);
        return 1;
    }
    if (inc_len != 137) {
        fprintf(stderr, "FAIL: incbin len expected 137, got %zu\n", inc_len);
        return 1;
    }
    if (memcmp(inc_p, inc1_p, 137) != 0) {
        fprintf(stderr, "FAIL: 1-name and 2-name incbin content mismatch\n");
        return 1;
    }
    if (inc_p[0] != 13 || inc_p[10] != 0 || inc_p[12] != 0xff || inc_p[13] != 0xfe || inc_p[136] != ((136 * 37 + 13) & 0xff)) {
        fprintf(stderr, "FAIL: incbin content corruption\n");
        return 1;
    }

    /* 3. static-symbol-addr */
    if (c_get_ext_sym() != (void*)g_c_magic_table) {
        fprintf(stderr, "FAIL: static-symbol-addr mismatch %p != %p\n", c_get_ext_sym(), (void*)g_c_magic_table);
        return 1;
    }

    /* 4. --feature / cond-expand */
    if (c_check_feature_val() != (expect_feature ? 777 : 222)) {
        fprintf(stderr, "FAIL: cond-expand value %d != %d\n", c_check_feature_val(), expect_feature ? 777 : 222);
        return 1;
    }

    /* 5. All C types round-trip */
    if (s16_id_i8(-128) != -128 || s16_id_i8(127) != 127) { fprintf(stderr, "FAIL i8\n"); return 1; }
    if (s16_id_u8(0) != 0 || s16_id_u8(255) != 255) { fprintf(stderr, "FAIL u8\n"); return 1; }
    if (s16_id_i16(-32768) != -32768 || s16_id_i16(32767) != 32767) { fprintf(stderr, "FAIL i16\n"); return 1; }
    if (s16_id_u16(0) != 0 || s16_id_u16(65535) != 65535) { fprintf(stderr, "FAIL u16\n"); return 1; }
    if (s16_id_i32(INT32_MIN) != INT32_MIN || s16_id_i32(INT32_MAX) != INT32_MAX) { fprintf(stderr, "FAIL i32\n"); return 1; }
    if (s16_id_u32(0u) != 0u || s16_id_u32(0xFFFFFFFFu) != 0xFFFFFFFFu) { fprintf(stderr, "FAIL u32\n"); return 1; }
    if (s16_id_i64(-12345678901234LL) != -12345678901234LL) { fprintf(stderr, "FAIL i64\n"); return 1; }
    if (s16_id_size_t((size_t)0x123456789ULL) != (size_t)0x123456789ULL) { fprintf(stderr, "FAIL size_t\n"); return 1; }
    if (s16_id_u64(0xFFFFFFFFFFFFFFFFULL) != 0xFFFFFFFFFFFFFFFFULL || s16_id_u64(1ULL) != 1ULL) { fprintf(stderr, "FAIL u64\n"); return 1; }
    if (s16_ptr_offset((void*)0x1000, 64) != (void*)0x1040) { fprintf(stderr, "FAIL ptr\n"); return 1; }
    if (s16_negate_bool(false) != true || s16_negate_bool(true) != false) { fprintf(stderr, "FAIL bool\n"); return 1; }

    /* 6. obj allocation & roundtrip */
    void* p = s16_make_pair_obj(100, 234);
    if (s16_sum_pair_obj(p) != 334) { fprintf(stderr, "FAIL obj\n"); return 1; }

    /* 7. void return */
    uint64_t cnt = 10;
    s16_void_bump(&cnt);
    if (cnt != 11) { fprintf(stderr, "FAIL void_bump %llu\n", (unsigned long long)cnt); return 1; }

    /* 8. u64 = 1 ((1 & 7) == 1) across heavy allocation + GC */
    if (s16_u64_alloc_gc(1ULL, 2000) != 43ULL) { fprintf(stderr, "FAIL u64_alloc_gc\n"); return 1; }

    /* 9. (declare (no-alloc)) with >6 args (8 args) */
    int64_t sum8 = s16_noalloc_sum8(-10, 200, -300, 40000, -50000, 3000000000U, -10000000000LL, 123456789ULL);
    int64_t exp8 = -10 + 200 - 300 + 40000 - 50000 + 3000000000LL - 10000000000LL + 123456789LL;
    if (sum8 != exp8) {
        fprintf(stderr, "FAIL sum8: got %lld, exp %lld\n", (long long)sum8, (long long)exp8);
        return 1;
    }

    /* 10. Allocating >6 args (9 args) with raw_buf (2 raw64s + 7 non-raw) + GC */
    uint8_t byte_arr[4] = { 10, 20, 30, 40 };
    uint64_t r9 = s16_alloc_raw_mix9(byte_arr, -5, 250, -1000, 60000, -100000, 0x80000005u, 1ULL, true);
    uint64_t exp9 = 30ULL + 1ULL + (uint64_t)(-5 + 250 - 1000 + 60000 - 100000 + 0x80000005LL + 1);
    if (r9 != exp9) {
        fprintf(stderr, "FAIL alloc_raw_mix9: got %llu, exp %llu\n", (unsigned long long)r9, (unsigned long long)exp9);
        return 1;
    }
    if (s16_alloc_raw_mix9(byte_arr, 1, 2, 3, 4, 5, 6, 7ULL, false) != (uint64_t)(30 + 7 + 21)) {
        fprintf(stderr, "FAIL alloc_raw_mix9 false\n");
        return 1;
    }

    /* 11. Nested Scheme -> C -> Scheme -> C -> Scheme recursion + nursery allocation sync */
    int64_t nres = s16_nested_outer(3, 1000);
    if (nres != 1073) {
        fprintf(stderr, "FAIL nested recursion: got %lld\n", (long long)nres);
        return 1;
    }

    /* 12. Separately compiled library C export + incbin */
    if (s16_lib_fn(17, 25) != 42) {
        fprintf(stderr, "FAIL s16_lib_fn\n");
        return 1;
    }
    if (s16_lib_inc_size() != 137) {
        fprintf(stderr, "FAIL s16_lib_inc_size: got %zu\n", s16_lib_inc_size());
        return 1;
    }

    printf("C DRIVER: All C-to-Scheme typed export & static asset checks PASSED!\n");
    return 0;
}
EOF

mkdir -p "$TMPDIR/libs/testmod"
cat > "$TMPDIR/libs/testmod/assets.sld" <<EOF
(define-library (testmod assets)
  (export s16_lib_fn s16_lib_inc_size lib-inc-start lib-inc-end)
  (import (scheme base))
  (begin
    (define-static-incbin lib-inc-start lib-inc-end "$TMPDIR/payload.bin" 64)
    (define-c-export (s16_lib_fn (a i32) (b i32)) -> i32
      (+ a b))
    (define-c-export (s16_lib_inc_size) -> size_t
      (ptr-diff lib-inc-end lib-inc-start))))
EOF

cat > "$TMPDIR/prog.scm" <<EOF
(import (scheme base)
        (scheme write)
        (testmod assets))

(define-foreign c-run-all-tests (int) int "c_run_all_tests")
(define-foreign c-mid-callback (int64 int64) int64 "c_mid_callback")

(define-static-buffer bss-buf 4096 4096 bss)
(define-static-buffer data-buf 256 4096 data)
(define-static-buffer ro-buf 128 64 rodata)
(define-static-incbin inc-start inc-end "$TMPDIR/payload.bin" 4096)
(define-static-incbin inc-one "$TMPDIR/payload.bin" 16)

(define (check-feat)
  (cond-expand
    ((and debug-checks (not missing-feature)) 777)
    (else 222)))

(define-c-export (c_get_bss_buf) -> ptr bss-buf)
(define-c-export (c_get_data_buf) -> ptr data-buf)
(define-c-export (c_get_ro_buf) -> ptr ro-buf)
(define-c-export (c_get_incbin_len) -> size_t (ptr-diff inc-end inc-start))
(define-c-export (c_get_incbin_start) -> ptr inc-start)
(define-c-export (c_get_incbin_one) -> ptr inc-one)
(define-c-export (c_get_ext_sym) -> ptr (static-symbol-addr g_c_magic_table))
(define-c-export (c_check_feature_val) -> i32 (check-feat))

(define-c-export (s16_id_i8 (v i8)) -> i8 v)
(define-c-export (s16_id_u8 (v u8)) -> u8 v)
(define-c-export (s16_id_i16 (v i16)) -> i16 v)
(define-c-export (s16_id_u16 (v u16)) -> u16 v)
(define-c-export (s16_id_i32 (v i32)) -> i32 v)
(define-c-export (s16_id_u32 (v u32)) -> u32 v)
(define-c-export (s16_id_i64 (v i64)) -> i64 v)
(define-c-export (s16_id_size_t (v size_t)) -> size_t v)
(define-c-export (s16_id_u64 (v u64)) -> u64 v)
(define-c-export (s16_ptr_offset (p ptr) (off i64)) -> ptr (ptr+ p off))
(define-c-export (s16_negate_bool (b bool)) -> bool (not b))
(define-c-export (s16_make_pair_obj (a i64) (b i64)) -> obj (cons a b))
(define-c-export (s16_sum_pair_obj (p obj)) -> i64 (+ (car p) (cdr p)))
(define-c-export (s16_void_bump (p ptr)) -> void
  (let ((cur (raw-ptr-read-u64 p 0)))
    (raw-ptr-write-u64! p 0 (u64+ cur 1))))

(define-c-export (s16_u64_alloc_gc (u u64) (iters i64)) -> u64
  (let loop ((i 0) (acc '()))
    (if (< i iters)
        (loop (+ i 1) (cons i acc))
        (begin
          (collect-garbage 'minor)
          ;; Allocate a few more pairs to exercise post-GC nursery pointer sync
          (let ((tail (cons 1 (cons 2 acc))))
            (u64+ u (if (pair? tail) (fixnum->ptr 42) (fixnum->ptr 0))))))))

(define-c-export (s16_noalloc_sum8 (a i8) (b u8) (c i16) (d u16) (e i32) (f u32) (g i64) (h size_t)) -> i64
  (declare (no-alloc))
  (%bin+ (%bin+ (%bin+ a b) (%bin+ c d))
         (%bin+ (%bin+ e f) (%bin+ g h))))

(define-c-export (s16_alloc_raw_mix9 (p ptr) (a i8) (b u8) (c i16) (d u16) (e i32) (f u32) (g u64) (h bool)) -> u64
  (let* ((xs (list a b c d e f))
         (byte2 (raw-ptr-read-u8 p 2))
         (total (let loop ((l xs) (s 0))
                  (if (null? l) s (loop (cdr l) (+ s (car l))))))
         (flag-add (if h 1 0)))
    (collect-garbage 'minor)
    (u64+ (u64+ (fixnum->ptr byte2) g) (fixnum->ptr (+ total flag-add)))))

(define-c-export (s16_nested_outer (depth i64) (acc i64)) -> i64
  (let ((dummy (list depth acc)))
    (c-mid-callback depth (+ acc (if (pair? dummy) 0 1)))))

;; Test calling a raw64 define-c-export back from Scheme too
(let ((r (c-run-all-tests (cond-expand (debug-checks 1) (else 0)))))
  (if (not (= r 0))
      (error "c_run_all_tests failed" r)))

(let ((s16-ret (s16_u64_alloc_gc (fixnum->ptr 1) 100)))
  (if (not (u64=? s16-ret 43))
      (error "Scheme call to use-raw-buf? define-c-export failed" s16-ret)))

(display "PASS: scheme driver\n")
EOF

$CC -O2 -Wall -Werror -c "$TMPDIR/helpers.c" -o "$TMPDIR/helpers.o"

echo "[1/4] Testing separate compilation --compile-lib --emit-obj + whole-program .s (with --feature debug-checks)..."
$COMPILER --use-stdlib -L "testmod=$TMPDIR/libs" --compile-lib "$TMPDIR/libs/testmod/assets.sld" -i "$TMPDIR/assets.s16i" --emit-obj "$TMPDIR/assets.o"
$COMPILER --use-stdlib --feature debug-checks -L "testmod=$TMPDIR/libs" --use-lib "$TMPDIR/assets.s16i" "$TMPDIR/prog.scm" -S "$TMPDIR/prog.s"
$CC -O2 -no-pie -rdynamic "$RUNTIME_OBJ" "$TMPDIR/prog.s" "$TMPDIR/assets.o" "$TMPDIR/helpers.o" "$STDLIB" -o "$TMPDIR/test_s" -ldl -lm -lpthread
SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1 "$TMPDIR/test_s"

echo "[2/4] Testing direct ELF64 --emit-obj backend (without debug-checks) + section/symbol verification..."
$COMPILER --use-stdlib -L "testmod=$TMPDIR/libs" --use-lib "$TMPDIR/assets.s16i" --emit-obj "$TMPDIR/prog.o" "$TMPDIR/prog.scm"
readelf -S "$TMPDIR/prog.o" | grep -q "NOBITS" || { echo "FAIL: .bss NOBITS missing in prog.o"; readelf -S "$TMPDIR/prog.o"; exit 1; }
if readelf -Ws "$TMPDIR/prog.o" | grep "__s16_cimpl_" | grep -q "GLOBAL"; then
  echo "FAIL: __s16_cimpl_* should not be GLOBAL!"
  readelf -Ws "$TMPDIR/prog.o" | grep "__s16_cimpl_"
  exit 1
fi
readelf -Ws "$TMPDIR/prog.o" | grep "s16_alloc_raw_mix9" | grep -q "GLOBAL" || { echo "FAIL: s16_alloc_raw_mix9 not GLOBAL"; exit 1; }
$CC -O2 -no-pie -rdynamic "$RUNTIME_OBJ" "$TMPDIR/prog.o" "$TMPDIR/assets.o" "$TMPDIR/helpers.o" "$STDLIB" -o "$TMPDIR/test_o" -ldl -lm -lpthread
SCHEME16_GC_VALIDATE=1 SCHEME16_GC_POISON=1 "$TMPDIR/test_o"

echo "[3/4] Testing --freestanding --no-simd --emit-obj and .s with zero XMM..."
cat > "$TMPDIR/fs_mod.scm" <<EOF
(define-static-buffer fs-bss 4096 4096 bss)
(define-static-incbin fs-inc "$TMPDIR/payload.bin" 16)
(define-c-export (fs_sum_noalloc (a i32) (b u64)) -> u64
  (declare (no-alloc))
  (u64+ (fixnum->ptr a) b))
(define-c-export (fs_alloc_test (u u64) (x i64)) -> u64
  (let ((p (cons x 9)))
    (u64+ u (fixnum->ptr (car p)))))
(define-c-export (fs_noffi_test (u u64) (x i64)) -> u64
  (declare (no-ffi-frame))
  (let ((p (cons x 11)))
    (u64+ u (fixnum->ptr (car p)))))
(ptr->fixnum (ptr+ fs-bss (raw-ptr-read-u8 fs-inc 0)))
EOF
$COMPILER --freestanding --no-simd --freestanding-thread-getter=func:test_get_thread "$TMPDIR/fs_mod.scm" -S "$TMPDIR/fs.s"
if grep -q "%xmm" "$TMPDIR/fs.s"; then
  echo "FAIL: %xmm leaked into freestanding .s"
  exit 1
fi
if awk '/^fs_noffi_test:/,/^\.Lend_fs_noffi_test:/' "$TMPDIR/fs.s" | grep -q -E 'in_c_runtime|test_get_thread'; then
  echo "FAIL: (declare (no-ffi-frame)) emitted thread-enter/exit FFI frame code in fs_noffi_test"
  exit 1
fi
$COMPILER --freestanding --no-simd --freestanding-thread-getter=func:test_get_thread --emit-obj "$TMPDIR/fs.o" "$TMPDIR/fs_mod.scm"
if objdump -d "$TMPDIR/fs.o" | grep -q "xmm"; then
  echo "FAIL: xmm leaked into freestanding --emit-obj"
  exit 1
fi

echo "[4/4] Verifying --compile-lib -S + --compile-lib --emit-obj incbin equality & untyped define-c-export rejection..."
$COMPILER --use-stdlib -L "testmod=$TMPDIR/libs" --compile-lib "$TMPDIR/libs/testmod/assets.sld" -i "$TMPDIR/assets2.s16i" -S "$TMPDIR/assets.s"
grep -q "\.incbin" "$TMPDIR/assets.s" || { echo "FAIL: .incbin missing in assets.s"; exit 1; }
grep -q "in_c_runtime" "$TMPDIR/prog.s" || { echo "FAIL: in_c_runtime missing in prog.s"; exit 1; }

cat > "$TMPDIR/bad_legacy.scm" <<'EOF'
(define-c-export (legacy_add x y) int (+ x y))
EOF
if $COMPILER "$TMPDIR/bad_legacy.scm" -S "$TMPDIR/bad_legacy.s" 2>/dev/null; then
  echo "FAIL: untyped define-c-export unexpectedly succeeded"
  exit 1
fi

cat > "$TMPDIR/bad_no_arrow.scm" <<'EOF'
(define-c-export (no_arrow (x i64)) i64 x)
EOF
if $COMPILER "$TMPDIR/bad_no_arrow.scm" -S "$TMPDIR/bad_no_arrow.s" 2>/dev/null; then
  echo "FAIL: missing -> ret-type define-c-export unexpectedly succeeded"
  exit 1
fi

echo "=== All --feature, Static Buffers/Incbins & Typed define-c-export Tests PASSED! ==="

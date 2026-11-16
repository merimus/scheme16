#!/usr/bin/env bash
set -euo pipefail

COMPILER="${1:-./build/stage-dev}"
CC="${CC:-clang-19}"

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

mkdir -p "$TMPDIR/kern/core" "$TMPDIR/kern/fs"

echo "=== Running Freestanding Multi-Module & cond-expand Tests ($COMPILER) ==="

# Library 1: (sagos core macros) — exports syntax-rules macro generating defs + allocating helper
cat > "$TMPDIR/kern/core/macros.sld" <<'EOF'
(define-library (sagos core macros)
  (export define-flag allocating-helper cross-alloc-wrapper hal-val k+ k=)
  (cond-expand
    (freestanding
      (begin
        (define (hal-val) 111)))
    (else
      (import (scheme base))
      (begin
        (define (hal-val) 222))))
  (begin
    (define (k+ a b) (%bin+ a b))
    (define (k= a b) (%bin= a b))
    (define-syntax define-flag
      (syntax-rules ()
        ((define-flag name pred-name bit-idx)
         (begin
           (define name bit-idx)
           (define (pred-name x) (k= x name))))))
    (define (allocating-helper x)
      (cons x x))
    (define (cross-alloc-wrapper x)
      (allocating-helper x))))
EOF

# Library 2: (sagos fs file-ops) stored as snake_case file_ops.sld to test -L prefix=dir + snake_case fallback + let* + macro defs
cat > "$TMPDIR/kern/fs/file_ops.sld" <<'EOF'
(define-library (sagos fs file-ops)
  (export FLAG_READ flag-read? test-node-size test-node-val compute-with-letstar ok-no-alloc)
  (import (sagos core macros))
  (begin
    (define-flag FLAG_READ flag-read? 7)
    (define-kernel-struct test-node
      (val u64))
    (define (compute-with-letstar FLAG_READ)
      (let* ((val (k+ FLAG_READ 10))
             (next (k+ val (hal-val))))
        next))
    (define (ok-no-alloc x)
      (declare (no-alloc))
      (k+ x FLAG_READ))))
EOF

# Bad Library 3: declares (no-alloc) and transitively calls cross-alloc-wrapper from (sagos core macros)
cat > "$TMPDIR/kern/fs/bad_noalloc.sld" <<'EOF'
(define-library (sagos fs bad-noalloc)
  (export bad-irq-fn)
  (import (sagos core macros))
  (begin
    (define (bad-irq-fn x)
      (declare (no-alloc))
      (cross-alloc-wrapper x))))
EOF

cat > "$TMPDIR/main_free.scm" <<'EOF'
(import (sagos core macros) (sagos fs file-ops))
(define (kmain)
  (k+ (if (flag-read? 7) 1 0)
      (k+ test-node-size
          (k+ (compute-with-letstar 5)
              (ok-no-alloc 3)))))
EOF

echo "  [1/4] Testing freestanding separate compilation (-L sagos=..., macro defs, define-kernel-struct, cond-expand freestanding)..."
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/core/macros.sld" -i "$TMPDIR/macros.s16i" -S "$TMPDIR/macros.s"
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/fs/file_ops.sld" --use-lib "$TMPDIR/macros.s16i" -i "$TMPDIR/file_ops.s16i" -S "$TMPDIR/file_ops.s"
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --use-lib "$TMPDIR/macros.s16i" --use-lib "$TMPDIR/file_ops.s16i" "$TMPDIR/main_free.scm" -S "$TMPDIR/main_free.s"

if grep -q "lib_scheme_base_flush-output-port" "$TMPDIR/macros.s" "$TMPDIR/file_ops.s" "$TMPDIR/main_free.s"; then
  echo "FAIL: freestanding assembly unexpectedly references lib_scheme_base_flush-output-port!"
  exit 1
fi
if ! grep -q "scheme_module_desc__lib_sagos_fs_file_ops" "$TMPDIR/file_ops.s"; then
  echo "FAIL: missing module descriptor symbol in file_ops.s"
  exit 1
fi

echo "  [2/4] Verifying .s16i invariants metadata and cross-module (no-alloc) hazard rejection..."
if ! grep -q "(invariants " "$TMPDIR/macros.s16i" || ! grep -q "lib_sagos_core_macros_cross-alloc-wrapper" "$TMPDIR/macros.s16i"; then
  echo "FAIL: macros.s16i missing transitive allocating invariant for cross-alloc-wrapper"
  cat "$TMPDIR/macros.s16i"
  exit 1
fi

if "$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/fs/bad_noalloc.sld" --use-lib "$TMPDIR/macros.s16i" \
  -i "$TMPDIR/bad.s16i" -S "$TMPDIR/bad.s" >"$TMPDIR/bad.log" 2>&1; then
  echo "FAIL: expected bad_noalloc.sld to fail cross-module (no-alloc) invariant check!"
  exit 1
fi
if ! grep -q "ALLOCATION HAZARD" "$TMPDIR/bad.log"; then
  echo "FAIL: expected ALLOCATION HAZARD diagnostic in bad.log, got:"
  cat "$TMPDIR/bad.log"
  exit 1
fi

cat > "$TMPDIR/kern/fs/bad_unbound.sld" <<'EOF'
(define-library (sagos fs bad-unbound)
  (export call-unbound)
  (import (sagos core macros))
  (begin
    (define (call-unbound x)
      (k+ x (nonexistent-fn x)))))
EOF

if "$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/fs/bad_unbound.sld" --use-lib "$TMPDIR/macros.s16i" \
  -i "$TMPDIR/bad_unbound.s16i" -S "$TMPDIR/bad_unbound.s" >"$TMPDIR/bad_unbound.log" 2>&1; then
  echo "FAIL: expected bad_unbound.sld with imports to fail on unbound global!"
  exit 1
fi
if ! grep -q "Unbound global variable in freestanding mode" "$TMPDIR/bad_unbound.log"; then
  echo "FAIL: expected Unbound global diagnostic in bad_unbound.log, got:"
  cat "$TMPDIR/bad_unbound.log"
  exit 1
fi

echo "  [3/4] Testing host-mode cond-expand + linked execution with runtime_standalone.o..."
cat > "$TMPDIR/main_host.scm" <<'EOF'
(import (scheme base) (scheme write) (sagos core macros) (sagos fs file-ops))
(display "host:")
(write (compute-with-letstar 5))
(newline)
EOF

make -s build/runtime_standalone.o build/stdlib/scheme_base.s16i build/stdlib/scheme_write.s16i
"$COMPILER" -L "sagos=$TMPDIR/kern" --use-stdlib \
  --compile-lib "$TMPDIR/kern/core/macros.sld" -i "$TMPDIR/macros_h.s16i" -o "$TMPDIR/macros_h.o"
"$COMPILER" -L "sagos=$TMPDIR/kern" --use-stdlib \
  --compile-lib "$TMPDIR/kern/fs/file_ops.sld" --use-lib "$TMPDIR/macros_h.s16i" -i "$TMPDIR/file_ops_h.s16i" -o "$TMPDIR/file_ops_h.o"
"$COMPILER" -L "sagos=$TMPDIR/kern" --use-stdlib \
  --use-lib "$TMPDIR/macros_h.s16i" --use-lib "$TMPDIR/file_ops_h.s16i" "$TMPDIR/main_host.scm" -o "$TMPDIR/main_host.o"

# Runtime link requires scheme_base.o + scheme_write.o from build/stdlib
"$CC" -no-pie -rdynamic -pthread build/runtime_standalone.o \
  build/stdlib/scheme_base.o build/stdlib/scheme_write.o \
  "$TMPDIR/macros_h.o" "$TMPDIR/file_ops_h.o" "$TMPDIR/main_host.o" -o "$TMPDIR/app_host" -ldl -lm

OUT_HOST=$("$TMPDIR/app_host")
if [ "$OUT_HOST" != "host:237" ]; then
  echo "FAIL: expected host:237 (compute-with-letstar 5 => 5+10+222), got '$OUT_HOST'"
  exit 1
fi

echo "  [4/5] Testing cross-module multi-arg define-foreign-leaf inline-def round-trip..."
cat > "$TMPDIR/kern/core/ffi_leaf.sld" <<'EOF'
(define-library (sagos core ffi_leaf)
  (export leaf-add-2 leaf-read-u8 c_exported_fn c_exported_sym)
  (begin
    (define-foreign-leaf leaf-add-2 (int int) int "k_dummy_add2")
    (define (leaf-read-u8 p off)
      (leaf-add-2 p off))
    (define-c-export (c_exported_fn (x i32)) -> i32
      x)
    (define (c_exported_sym x)
      (declare (export-c-symbol custom_c_sym))
      x)))
EOF
cat > "$TMPDIR/kern/core/ffi_caller.sld" <<'EOF'
(define-library (sagos core ffi_caller)
  (export call-leaf)
  (import (sagos core ffi_leaf))
  (begin
    (define (call-leaf a b)
      (leaf-read-u8 a b))))
EOF
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/core/ffi_leaf.sld" -i "$TMPDIR/ffi_leaf.s16i" -S "$TMPDIR/ffi_leaf.s"
grep -q "\.globl c_exported_fn" "$TMPDIR/ffi_leaf.s" || { echo "FAIL: missing .globl c_exported_fn"; exit 1; }
grep -q "\.globl custom_c_sym" "$TMPDIR/ffi_leaf.s" || { echo "FAIL: missing .globl custom_c_sym"; exit 1; }
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/core/ffi_caller.sld" --use-lib "$TMPDIR/ffi_leaf.s16i" -i "$TMPDIR/ffi_caller.s16i" -S "$TMPDIR/ffi_caller.s"

# Library 6 & 7: Regression check for Program first-binding external mutable global reference (S16G_ must be loaded in fn, not captured at init)
cat > "$TMPDIR/kern/core/mut_base.sld" <<'EOF'
(define-library (sagos core mut_base)
  (export *mut-base* mut-init! mut-add)
  (begin
    (define *mut-base* 0)
    (define (mut-init! v) (set! *mut-base* v))
    (define (mut-add x) (%bin+ *mut-base* x))))
EOF

cat > "$TMPDIR/kern/core/mut_user.sld" <<'EOF'
(define-library (sagos core mut_user)
  (export first-reader)
  (import (sagos core mut_base))
  (begin
    (define (first-reader x) (%bin+ *mut-base* x))))
EOF

cat > "$TMPDIR/kern/core/mut_inline_user.sld" <<'EOF'
(define-library (sagos core mut_inline_user)
  (export first-inline)
  (import (sagos core mut_base))
  (begin
    (define (first-inline x) (mut-add x))))
EOF

"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/core/mut_base.sld" -i "$TMPDIR/mut_base.s16i" -S "$TMPDIR/mut_base.s"
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/core/mut_user.sld" --use-lib "$TMPDIR/mut_base.s16i" -i "$TMPDIR/mut_user.s16i" -S "$TMPDIR/mut_user.s"
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" \
  --compile-lib "$TMPDIR/kern/core/mut_inline_user.sld" --use-lib "$TMPDIR/mut_base.s16i" -i "$TMPDIR/mut_inline_user.s16i" -S "$TMPDIR/mut_inline_user.s"

# Verify neither init routine captures *mut-base* in a closure; each function body must load S16G_...(%rip) directly.
if awk '/^scheme_module_init__lib_sagos_core_mut_user:/,/^\.Lend_scheme_module_init__lib_sagos_core_mut_user/' "$TMPDIR/mut_user.s" | grep -q "S16G_lib__sagos__core__mut__base___2Amut_2Dbase_2A_slot"; then
  echo "FAIL: mut_user init captured *mut-base* into first-reader closure instead of global ref!"
  exit 1
fi
if awk '/^scheme_module_init__lib_sagos_core_mut_inline_user:/,/^\.Lend_scheme_module_init__lib_sagos_core_mut_inline_user/' "$TMPDIR/mut_inline_user.s" | grep -q "S16G_lib__sagos__core__mut__base___2Amut_2Dbase_2A_slot"; then
  echo "FAIL: mut_inline_user init captured *mut-base* into first-inline closure instead of global ref!"
  exit 1
fi
grep -q "S16G_lib__sagos__core__mut__base___2Amut_2Dbase_2A_slot(%rip)" "$TMPDIR/mut_user.s" || { echo "FAIL: mut_user missing direct S16G load"; exit 1; }
grep -q "S16G_lib__sagos__core__mut__base___2Amut_2Dbase_2A_slot(%rip)" "$TMPDIR/mut_inline_user.s" || { echo "FAIL: mut_inline_user missing direct S16G load"; exit 1; }

echo "  [6/6] Testing freestanding (scheme case-lambda), (scheme match), (srfi 8/26/143)..."
S16_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
for sld in scheme/case-lambda.sld scheme/match.sld srfi/8.sld srfi/26.sld srfi/143.sld; do
  b=$(basename "$sld" .sld)
  "$COMPILER" --freestanding -L "$S16_ROOT/src" \
    --compile-lib "$S16_ROOT/src/$sld" -i "$TMPDIR/$b.s16i" -S "$TMPDIR/$b.s"
  if grep -qE "lib_scheme_base|lib_scheme_inexact|lib_srfi_69" "$TMPDIR/$b.s" "$TMPDIR/$b.s16i"; then
    echo "FAIL: freestanding $sld leaked scheme_base/inexact/srfi_69!"
    exit 1
  fi
done
cat > "$TMPDIR/kern/core/use_std.sld" <<'EOF'
(define-library (sagos core use_std)
  (export run-std fx-noalloc-test)
  (import (scheme case-lambda) (scheme match) (srfi 8) (srfi 26) (srfi 143))
  (begin
    (define (add a b) (%bin+ a b))
    (define (mul a b) (%bin* a b))
    (define (fx-noalloc-test x)
      (declare (no-alloc))
      (fx+ (fxand x #xff) (fxarithmetic-shift-right x 8)))
    (define cl-fn
      (case-lambda
        ((a) (%bin+ a 10))
        ((a b) (%bin+ a b))))
    (define (match-test p)
      (match p
        ((a . b) (%bin+ a b))
        (42 100)
        (_ 0)))
    (define (run-std x)
      (let* ((f (cut add <> 5))
             (g (cute mul <> (%bin+ x 1))))
        (receive (p q) (values (f x) (g 2))
          (%bin+ (cl-fn p q)
                 (%bin+ (match-test (cons p q))
                        (%bin+ (fx-noalloc-test x) (fxsqrt 81)))))))))
EOF
"$COMPILER" --freestanding -L "sagos=$TMPDIR/kern" -L "$S16_ROOT/src" \
  --compile-lib "$TMPDIR/kern/core/use_std.sld" \
  --use-lib "$TMPDIR/case-lambda.s16i" --use-lib "$TMPDIR/match.s16i" \
  --use-lib "$TMPDIR/8.s16i" --use-lib "$TMPDIR/26.s16i" --use-lib "$TMPDIR/143.s16i" \
  -i "$TMPDIR/use_std.s16i" -S "$TMPDIR/use_std.s"

echo "  [6/6] All freestanding multi-module, cond-expand & stdlib checks PASSED!"

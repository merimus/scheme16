#ifndef GC_SCAN_H
#define GC_SCAN_H

#include "runtime.h"
#include "gc.h"
#include "threads.h"
#include "stackmap.h"
#include "validator.h"

typedef intptr_t (*gc_forward_slot_fn_t)(void* ctx, intptr_t val, const char* desc, intptr_t* slot_ptr);
typedef void (*gc_mark_native_fn_t)(void* native_ptr);

static inline __attribute__((always_inline)) void gc_trace_stack_chain_generic(
    thread_t* t,
    void** callee_frame,
    gc_forward_slot_fn_t forward_fn,
    void* ctx
) {
    if (callee_frame == NULL) return;
    void** curr = (void**)callee_frame[0];

    while (curr != NULL) {
        if (((uintptr_t)curr & 7) != 0 || (uintptr_t)curr < 0x1000) {
            break;
        }
        if (curr == (void**)t->stack_bottom) {
            break;
        }
        void* saved_rbp = curr[0];
        void* ret_addr = callee_frame[1];
        stackmap_entry_t* sm = get_stackmap_entry(ret_addr);

        if (sm != NULL) {
            for (uint64_t j = 0; j < sm->local_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    *slot_ptr = forward_fn(ctx, val, "stack local slot during GC", slot_ptr);
                }
            }
            for (uint64_t j = 0; j < sm->arg_count; j++) {
                intptr_t* slot_ptr = (intptr_t*)curr - sm->frame_size_in_words - 1 - j;
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    *slot_ptr = forward_fn(ctx, val, "stack arg slot during GC", slot_ptr);
                }
            }
        } else if (saved_rbp != NULL && ((uintptr_t)saved_rbp & 7) == 0 && (uintptr_t)saved_rbp >= 0x1000 &&
                   ((void**)saved_rbp)[0] == t->stack_bottom) {
            intptr_t eff_frame_size = (t->entry_frame_size > 0) ? t->entry_frame_size : ((t == &main_thread) ? scheme_entry_frame_size : 0);
            for (intptr_t i = 1; i < eff_frame_size; i++) {
                intptr_t* slot_ptr = (intptr_t*)((uint8_t*)curr - (i * 8));
                intptr_t val = *slot_ptr;
                if (is_heap_ptr(val)) {
                    *slot_ptr = forward_fn(ctx, val, "stack arg slot during GC", slot_ptr);
                }
            }
        }

        if (saved_rbp == t->stack_bottom || saved_rbp == NULL) {
            break;
        }
        int is_ffi_saved = 0;
        for (int d = 0; d < t->ffi_depth; d++) {
            if (saved_rbp == t->ffi_saved_rbp[d] || saved_rbp == t->ffi_entry_bottom_rbp[d]) {
                is_ffi_saved = 1;
                break;
            }
        }
        if (is_ffi_saved) {
            break;
        }
        if (((uintptr_t)saved_rbp & 7) != 0 || (uintptr_t)saved_rbp < 0x1000) {
            break;
        }
        callee_frame = curr;
        curr = (void**)saved_rbp;
    }
}

static inline __attribute__((always_inline)) void gc_trace_stack_for_thread_generic(
    thread_t* t,
    void* rbp_val,
    gc_forward_slot_fn_t forward_fn,
    void* ctx
) {
    if (t->stack_bottom == NULL) return;
    void* fake_frame[2];
    void** callee_frame;
    if (t->blocking_c_call_return_address) {
        fake_frame[0] = t->last_scheme_rbp;
        fake_frame[1] = t->blocking_c_call_return_address;
        callee_frame = fake_frame;
    } else {
        callee_frame = (void**)rbp_val;
    }
    gc_trace_stack_chain_generic(t, callee_frame, forward_fn, ctx);

    for (int d = 0; d < t->ffi_depth; d++) {
        if (t->ffi_saved_rbp[d] && t->ffi_saved_ret_addr[d]) {
            void* ffi_frame[2] = { t->ffi_saved_rbp[d], t->ffi_saved_ret_addr[d] };
            gc_trace_stack_chain_generic(t, ffi_frame, forward_fn, ctx);
        }
    }
}

static inline __attribute__((always_inline)) void gc_scan_single_object_generic(
    uint8_t* scan,
    gc_forward_slot_fn_t forward_fn,
    gc_mark_native_fn_t mark_native_fn,
    void* ctx
) {
    uint64_t header = *(uint64_t*)scan;
    uint64_t payload_size = GET_PAYLOAD_SIZE(header);
    uint64_t type = header & HEAP_TYPE_MASK;
    intptr_t* payload = (intptr_t*)(scan + 8);

    if (type == TYPE_PAIR || type == TYPE_RATIONAL || type == TYPE_COMPLEX) {
        if (is_heap_ptr(payload[0])) {
            payload[0] = forward_fn(ctx, payload[0], "pair/rational/complex slot 0 during heap scan", &payload[0]);
        }
        if (is_heap_ptr(payload[1])) {
            payload[1] = forward_fn(ctx, payload[1], "pair/rational/complex slot 1 during heap scan", &payload[1]);
        }
    } else if (type == TYPE_MUTEX || type == TYPE_CONDVAR) {
        if (mark_native_fn != NULL) {
            void* native_ptr = *(void**)payload;
            if (native_ptr) {
                mark_native_fn(native_ptr);
            }
        }
    } else if (type == TYPE_CLOSURE) {
        uint64_t captured_count = (payload_size / 8) - 1;
        for (uint64_t i = 0; i < captured_count; i++) {
            intptr_t old_val = payload[1 + i];
            if (is_heap_ptr(old_val)) {
                payload[1 + i] = forward_fn(ctx, old_val, "closure captured variable during heap scan", &payload[1 + i]);
            }
        }
    } else if (type == TYPE_CONTINUATION) {
        if (is_heap_ptr(payload[CONTINUATION_SLOT_EX_HANDLER])) {
            payload[CONTINUATION_SLOT_EX_HANDLER] = forward_fn(
                ctx, payload[CONTINUATION_SLOT_EX_HANDLER],
                "continuation handler during GC", &payload[CONTINUATION_SLOT_EX_HANDLER]
            );
        }
        intptr_t* scheme_rbp = (intptr_t*)payload[CONTINUATION_SLOT_RBP];
        intptr_t* scheme_rsp = (intptr_t*)payload[CONTINUATION_SLOT_RSP];
        uint8_t* stack_buf = (uint8_t*)&payload[CONTINUATION_SLOT_STACK_DATA];
        intptr_t stack_offset = stack_buf - (uint8_t*)scheme_rsp;
        void* cont_stack_bottom = (void*)payload[CONTINUATION_SLOT_STACK_BOTTOM];

        void** w_curr = (void**)scheme_rbp;
        void* curr_ret_addr = (void*)payload[CONTINUATION_SLOT_RET_ADDR];

        while (w_curr != NULL) {
            void** curr_copied = (void**)((uint8_t*)w_curr + stack_offset);
            if (w_curr == (void**)cont_stack_bottom) {
                break;
            }
            void* next_ret_addr = curr_copied[1];
            stackmap_entry_t* sm = get_stackmap_entry(curr_ret_addr);
            if (sm != NULL) {
                for (uint64_t j = 0; j < sm->local_count; j++) {
                    intptr_t* slot_ptr = (intptr_t*)curr_copied - 1 - j;
                    intptr_t val = *slot_ptr;
                    if (is_heap_ptr(val)) {
                        *slot_ptr = forward_fn(ctx, val, "continuation stack local during heap scan", slot_ptr);
                    }
                }
                for (uint64_t j = 0; j < sm->arg_count; j++) {
                    intptr_t* slot_ptr = (intptr_t*)curr_copied - sm->frame_size_in_words - 1 - j;
                    intptr_t val = *slot_ptr;
                    if (is_heap_ptr(val)) {
                        *slot_ptr = forward_fn(ctx, val, "continuation stack arg during heap scan", slot_ptr);
                    }
                }
            }
            curr_ret_addr = next_ret_addr;
            w_curr = (void**)curr_copied[0];
        }
    } else if (type == TYPE_DOWNWARD_CONTINUATION) {
        if (is_heap_ptr(payload[DOWNWARD_CONT_SLOT_EX_HANDLER])) {
            payload[DOWNWARD_CONT_SLOT_EX_HANDLER] = forward_fn(
                ctx, payload[DOWNWARD_CONT_SLOT_EX_HANDLER],
                "downward continuation exception handler during GC", &payload[DOWNWARD_CONT_SLOT_EX_HANDLER]
            );
        }
    } else if (type == TYPE_VECTOR) {
        uint64_t element_count = payload_size / 8;
        for (uint64_t i = 0; i < element_count; i++) {
            if (is_heap_ptr(payload[i])) {
                payload[i] = forward_fn(ctx, payload[i], "vector element during heap scan", &payload[i]);
            }
        }
    } else if (type == TYPE_PORT) {
        if (is_heap_ptr(payload[1])) {
            payload[1] = forward_fn(ctx, payload[1], "port filename during heap scan", &payload[1]);
        }
    } else if (type == TYPE_THREAD) {
        if (is_heap_ptr(payload[1])) {
            payload[1] = forward_fn(ctx, payload[1], "thread thunk during heap scan", &payload[1]);
        }
    }
}

static inline void format_bytes(char* buf, size_t buf_size, uint64_t bytes) {
    if (bytes >= 1024ULL * 1024 * 1024) {
        double gb = (double)bytes / (1024.0 * 1024.0 * 1024.0);
        if (gb == (uint64_t)gb) snprintf(buf, buf_size, "%luGB", (uint64_t)gb);
        else snprintf(buf, buf_size, "%.1fGB", gb);
    } else if (bytes >= 1024ULL * 1024) {
        double mb = (double)bytes / (1024.0 * 1024.0);
        if (mb == (uint64_t)mb) snprintf(buf, buf_size, "%luMB", (uint64_t)mb);
        else snprintf(buf, buf_size, "%.1fMB", mb);
    } else if (bytes >= 1024ULL) {
        double kb = (double)bytes / 1024.0;
        if (kb == (uint64_t)kb) snprintf(buf, buf_size, "%luKB", (uint64_t)kb);
        else snprintf(buf, buf_size, "%.1fKB", kb);
    } else {
        snprintf(buf, buf_size, "%luB", bytes);
    }
}

static inline void gc_apply_new_nursery_locked(thread_t* t, uint8_t* new_ptr, uint64_t new_nursery_size, int update_tls) REQUIRES(thread_table_mutex) {
    free(t->nursery_start);
    t->nursery_start = new_ptr;
    t->nursery_end = new_ptr + new_nursery_size;
    t->nursery_free = new_ptr;
    uint64_t margin = new_nursery_size / 8;
    if (margin > 8 * 1024 * 1024) margin = 8 * 1024 * 1024;
    t->nursery_end_effective = t->nursery_end - margin;
    if (t == &main_thread || update_tls) {
        nursery_start = new_ptr;
        nursery_end = t->nursery_end;
        nursery_end_effective = t->nursery_end_effective;
    }
}

static inline uint64_t gc_check_nursery_growth_size(thread_t* t, uint64_t nursery_sz) {
    double percent_moved = nursery_sz > 0 ? ((double)t->bytes_promoted_this_cycle / nursery_sz) * 100.0 : 0.0;
    uint64_t max_allowed_nursery = 64ULL * 1024 * 1024;
    if (old_gen_size / 8 < max_allowed_nursery) {
        max_allowed_nursery = old_gen_size / 8;
    }
    if (percent_moved > 30.0 && nursery_sz * 2 <= max_allowed_nursery) {
        t->consecutive_high_promotions++;
        if (t->consecutive_high_promotions >= 2) {
            t->consecutive_high_promotions = 0;
            return nursery_sz * 2;
        }
    } else {
        t->consecutive_high_promotions = 0;
    }
    return 0;
}

static inline void gc_maybe_grow_nursery(thread_t* t, uint64_t nursery_sz, int lock_table) {
    (void)lock_table;
    uint64_t new_nursery_size = gc_check_nursery_growth_size(t, nursery_sz);
    if (new_nursery_size > 0) {
        uint8_t* new_ptr = (uint8_t*)malloc(new_nursery_size);
        if (new_ptr) {
            scheme_rt_mutex_lock(&thread_table_mutex);
            gc_apply_new_nursery_locked(t, new_ptr, new_nursery_size, 1);
            scheme_rt_mutex_unlock(&thread_table_mutex);
        }
    }
}

static inline void gc_maybe_grow_nursery_locked(thread_t* t, uint64_t nursery_sz) REQUIRES(thread_table_mutex) {
    uint64_t new_nursery_size = gc_check_nursery_growth_size(t, nursery_sz);
    if (new_nursery_size > 0) {
        uint8_t* new_ptr = (uint8_t*)malloc(new_nursery_size);
        if (new_ptr) {
            gc_apply_new_nursery_locked(t, new_ptr, new_nursery_size, 0);
            char sz_str[32];
            format_bytes(sz_str, sizeof(sz_str), new_nursery_size);
            fprintf(stderr, "[GC] Doubled nursery size of thread %p to %s\n", t, sz_str);
        } else {
            fprintf(stderr, "[GC-WARNING] Failed to allocate memory to double nursery size of thread %p\n", t);
        }
    }
}

#endif // GC_SCAN_H

#include "runtime.h"
#include "validator.h"
#include "stackmap.h"

static inline int is_in_static_or_code_segment(uint8_t* ptr) {
    extern char __executable_start[];
    extern char _end[];
    if (ptr >= (uint8_t*)__executable_start && ptr < (uint8_t*)_end) {
        return 1;
    }
    Dl_info info;
    if (dladdr(ptr, &info) != 0 && info.dli_fbase != NULL) {
        return 1;
    }
    return 0;
}

int is_valid_heap_address(uint8_t* ptr) REQUIRES(thread_table_mutex) {
    int in_nursery = 0;
    
    // GC is active, thread_table is stable. No mutex lock is needed as other threads are suspended,
    // but we can query safely.
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t->initialized && t->nursery_start && ptr >= t->nursery_start && ptr < t->nursery_end) {
            in_nursery = 1;
            break;
        }
    }
    int in_old_gen_active = (old_gen_active_start != NULL && ptr >= old_gen_active_start && ptr < old_gen_active_end);
    int in_old_gen_inactive = (old_gen_inactive_start != NULL && ptr >= old_gen_inactive_start && ptr < old_gen_inactive_end);
    int in_static_segment = is_in_static_or_code_segment(ptr);
    
    return (in_nursery || in_old_gen_active || in_old_gen_inactive || in_static_segment);
}

int is_valid_heap_ptr(intptr_t val) REQUIRES(thread_table_mutex) {
    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 0;
    uint8_t* ptr = (uint8_t*)(val - HEAP_PTR_TAG);
    if (((uintptr_t)ptr & 7) != 0) return 0;
    return is_valid_heap_address(ptr);
}

int validate_heap_pointer(intptr_t val, const char* context_msg, void* slot_addr) REQUIRES(thread_table_mutex) {
    if (gc_validate == -1) {
        gc_validate = getenv("SCHEME16_GC_VALIDATE") ? 1 : 0;
    }
    if (!gc_validate) return 1;

    if ((val & HEAP_PTR_MASK) != HEAP_PTR_TAG) return 1; // Not a heap pointer, valid

    uint8_t* ptr = (uint8_t*)UNTAG_HEAP_PTR(val);

    int valid = 1;

    // 1. Alignment Check
    if (((uintptr_t)ptr & 7) != 0) {
        fprintf(stderr, "GC ERROR: Misaligned heap pointer 0x%lx in slot %p (%s)\n", (unsigned long)val, slot_addr, context_msg);
        valid = 0;
    }

    // 2. Bounds Check
    if (valid) {
        if (!is_valid_heap_address(ptr)) {
            fprintf(stderr, "GC ERROR: Out-of-bounds heap pointer 0x%lx in slot %p (%s)\n", (unsigned long)val, slot_addr, context_msg);
            valid = 0;
        }
    }

    // 3. Header Integrity Check
    if (valid) {
        int in_static = is_in_static_or_code_segment(ptr);
        uint64_t* hdr_ptr = PAYLOAD_TO_HEADER_PTR(ptr);
        uint64_t header = *hdr_ptr;

        if (!in_static && (header & (1ULL << 63))) { // Forwarding pointer (only for dynamic heap objects)
            intptr_t f_val = (intptr_t)(header & ~(1ULL << 63));
            if ((f_val & HEAP_PTR_MASK) != HEAP_PTR_TAG) {
                fprintf(stderr, "GC ERROR: Bad forwarding tag 0x%lx in header at %p for pointer 0x%lx (%s)\n", (unsigned long)f_val, hdr_ptr, (unsigned long)val, context_msg);
                valid = 0;
            } else {
                uint8_t* f_ptr = (uint8_t*)UNTAG_HEAP_PTR(f_val);
                if (((uintptr_t)f_ptr & 7) != 0) {
                    fprintf(stderr, "GC ERROR: Misaligned forwarding pointer 0x%lx in header at %p (%s)\n", (unsigned long)f_val, hdr_ptr, context_msg);
                    valid = 0;
                } else if ((f_ptr < old_gen_active_start || f_ptr >= old_gen_active_end) &&
                           (!old_gen_inactive_start || f_ptr < old_gen_inactive_start || f_ptr >= old_gen_inactive_end)) {
                    fprintf(stderr, "GC ERROR: Forwarding pointer 0x%lx points outside Old Gen spaces in slot %p (%s)\n", (unsigned long)f_val, slot_addr, context_msg);
                    valid = 0;
                }
            }
        } else { // Regular header
            uint64_t type = header & HEAP_TYPE_MASK;
            uint64_t payload_size = GET_PAYLOAD_SIZE(header);

            if (type > MAX_HEAP_TYPE) {
                fprintf(stderr, "GC ERROR: Invalid object type %ld in header 0x%lx at %p for pointer 0x%lx (%s)\n",
                        (long)type, (unsigned long)header, hdr_ptr, (unsigned long)val, context_msg);
                valid = 0;
            } else {
                uint64_t nursery_size = nursery_end - nursery_start;
                uint64_t max_size = nursery_size > old_gen_size ? nursery_size : old_gen_size;
                if (payload_size > max_size) {
                    fprintf(stderr, "GC ERROR: Absurd payload size %ld in header 0x%lx at %p for pointer 0x%lx (%s)\n",
                            (long)payload_size, (unsigned long)header, hdr_ptr, (unsigned long)val, context_msg);
                    valid = 0;
                }
            }
        }
    }

    if (!valid) {
        scheme_trigger_stackmap_dump();
        abort();
    }

    return 1;
}

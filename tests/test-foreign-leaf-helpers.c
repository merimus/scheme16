#include <stdint.h>
#include <stdbool.h>

int64_t k_smp_get_current_cpu(void) {
    return 3;
}

int32_t k_add_one(int32_t x) {
    return x + 1;
}

bool k_check_flag(bool flag) {
    return !flag;
}

int32_t k_atomic_cmpxchg(int32_t* ptr, int32_t expected, int32_t desired) {
    int32_t old = *ptr;
    if (old == expected) {
        *ptr = desired;
    }
    return old;
}

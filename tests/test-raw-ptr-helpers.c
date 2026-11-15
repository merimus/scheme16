#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

static uint8_t test_buffer[16384] __attribute__((aligned(4096)));

uint64_t k_get_kernel_base(void) {
    // A 64-bit kernel address where upper bits are set (sign-extended / non-fixnum)
    return 0xffffffff80001000ULL;
}

uint64_t k_get_phys_base(void) {
    // A 64-bit physical address > 2^32 (e.g. Limine framebuffer base 4GB)
    return 0x100000000ULL;
}

void* k_get_buffer_ptr(void) {
    memset(test_buffer, 0, sizeof(test_buffer));
    return (void*)test_buffer;
}

bool k_verify_buffer(uint64_t* ptr, uint64_t expected_val) {
    return (*ptr == expected_val);
}

uint64_t k_u64_echo(uint64_t val) {
    return val;
}

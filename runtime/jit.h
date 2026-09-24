#ifndef SCHEME16_JIT_H
#define SCHEME16_JIT_H

#include <stdint.h>

intptr_t scheme_jit_alloc_region(intptr_t text_total_val, intptr_t data_total_val);
intptr_t scheme_jit_resolve_symbol(intptr_t name_str);
intptr_t scheme_jit_resolve_tls_tpoff(intptr_t name_str);
intptr_t scheme_jit_run_linked_image(intptr_t text_full_bv, intptr_t rodata_full_bv, intptr_t data_full_bv, intptr_t meta_vec);

#endif

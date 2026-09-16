#ifndef SCHEME16_JIT_H
#define SCHEME16_JIT_H

#include <stdint.h>

intptr_t scheme_jit_execute_module(intptr_t text_bv, intptr_t rodata_bv, intptr_t data_bv, intptr_t sym_list, intptr_t reloc_list);

#endif

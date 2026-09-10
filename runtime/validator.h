#ifndef VALIDATOR_H
#define VALIDATOR_H

#include "runtime.h"

int is_valid_heap_address(uint8_t* ptr) REQUIRES(thread_table_mutex);
int is_valid_heap_ptr(intptr_t val) REQUIRES(thread_table_mutex);
int validate_heap_pointer(intptr_t val, const char* context_msg, void* slot_addr) REQUIRES(thread_table_mutex);

#endif // VALIDATOR_H

#ifndef VALIDATOR_H
#define VALIDATOR_H

#include "runtime.h"

int is_valid_heap_address(uint8_t* ptr);
int is_valid_heap_ptr(intptr_t val);
int validate_heap_pointer(intptr_t val, const char* context_msg, void* slot_addr);

#endif // VALIDATOR_H

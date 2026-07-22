#ifndef STACKMAP_H
#define STACKMAP_H

#include "runtime.h"

stackmap_entry_t* get_stackmap_entry(void* ret_addr);
const char* get_procedure_debug_name(void* ret_addr);
void scheme_backtrace(void);
void scheme_trigger_stackmap_dump_explicit(void* rbp_val, void* rsp_val);
void scheme_trigger_stackmap_dump(void);

#endif // STACKMAP_H

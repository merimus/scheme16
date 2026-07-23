#ifndef PROFILER_H
#define PROFILER_H

#include "runtime.h"

intptr_t scheme_start_profiler(void);
intptr_t scheme_stop_profiler(void);
intptr_t scheme_dump_profile_report(void);
void dump_heap_allocation_profile(void);
void dump_perf_map(void);

#endif // PROFILER_H

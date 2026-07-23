#include "runtime.h"
#include "profiler.h"
#include "stackmap.h"
#include <sys/time.h>

#define PROF_HT_SIZE 1024
static prof_sample_node_t* prof_sample_buckets[PROF_HT_SIZE];
static uint64_t total_prof_samples = 0;
static int profiler_running = 0;

static void prof_record_sample(const char* proc_name) {
    if (!proc_name) proc_name = "unknown/c-runtime";
    uint64_t hash = 5381;
    for (const char* p = proc_name; *p; p++) {
        hash = ((hash << 5) + hash) + *p;
    }
    uint64_t idx = hash % PROF_HT_SIZE;
    prof_sample_node_t* curr = prof_sample_buckets[idx];
    while (curr) {
        if (strcmp(curr->proc_name, proc_name) == 0) {
            curr->count++;
            total_prof_samples++;
            return;
        }
        curr = curr->next;
    }
    prof_sample_node_t* node = calloc(1, sizeof(prof_sample_node_t));
    node->proc_name = proc_name;
    node->count = 1;
    node->next = prof_sample_buckets[idx];
    prof_sample_buckets[idx] = node;
    total_prof_samples++;
}

static void scheme_sigprof_handler(int sig, siginfo_t* info, void* ucontext) {
    if (!profiler_running) return;
    ucontext_t* uc = (ucontext_t*)ucontext;
#if defined(__x86_64__)
    void* ip = (void*)uc->uc_mcontext.gregs[REG_RIP];
#else
    void* ip = NULL;
#endif
    if (ip) {
        const char* name = get_procedure_debug_name(ip);
        prof_record_sample(name);
    }
}

intptr_t scheme_start_profiler(void) {
    if (profiler_running) return 79;
    memset(prof_sample_buckets, 0, sizeof(prof_sample_buckets));
    total_prof_samples = 0;
    profiler_running = 1;
    
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = scheme_sigprof_handler;
    sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGPROF, &sa, NULL);
    
    struct itimerval timer;
    timer.it_interval.tv_sec = 0;
    timer.it_interval.tv_usec = 10000; // 10ms (100 Hz)
    timer.it_value = timer.it_interval;
    setitimer(ITIMER_PROF, &timer, NULL);
    return 79;
}

intptr_t scheme_stop_profiler(void) {
    if (!profiler_running) return 79;
    profiler_running = 0;
    struct itimerval timer;
    memset(&timer, 0, sizeof(timer));
    setitimer(ITIMER_PROF, &timer, NULL);
    return 79;
}

static int compare_prof_nodes(const void* a, const void* b) {
    const prof_sample_node_t* n1 = *(const prof_sample_node_t**)a;
    const prof_sample_node_t* n2 = *(const prof_sample_node_t**)b;
    if (n2->count > n1->count) return 1;
    if (n2->count < n1->count) return -1;
    return 0;
}

intptr_t scheme_dump_profile_report(void) {
    scheme_stop_profiler();
    fprintf(stderr, "\n==============================================================================\n");
    fprintf(stderr, "                           SCHEME16 CPU PROFILE                               \n");
    fprintf(stderr, "==============================================================================\n");
    fprintf(stderr, "Total Samples: %lu (~%.2f s CPU time)\n\n", total_prof_samples, (double)total_prof_samples * 0.01);
    
    if (total_prof_samples == 0) {
        fprintf(stderr, "No samples collected.\n");
        fprintf(stderr, "==============================================================================\n\n");
        return 79;
    }
    
    prof_sample_node_t* list[PROF_HT_SIZE * 2];
    int count = 0;
    for (int i = 0; i < PROF_HT_SIZE; i++) {
        prof_sample_node_t* curr = prof_sample_buckets[i];
        while (curr) {
            list[count++] = curr;
            curr = curr->next;
        }
    }
    qsort(list, count, sizeof(prof_sample_node_t*), compare_prof_nodes);
    
    fprintf(stderr, "%-45s %12s %10s\n", "Procedure Name", "Samples", "Self %");
    fprintf(stderr, "------------------------------------------------------------------------------\n");
    for (int i = 0; i < count; i++) {
        double pct = ((double)list[i]->count / (double)total_prof_samples) * 100.0;
        fprintf(stderr, "%-45s %12lu %9.1f%%\n", list[i]->proc_name, list[i]->count, pct);
    }
    fprintf(stderr, "==============================================================================\n\n");
    return 79;
}

// Allocation site profiler
extern allocation_site_t scheme_allocation_sites[] __attribute__((weak));
__attribute__((weak)) int scheme_allocation_site_count = 0;

static void scan_profile_region(uint8_t* start, uint8_t* free_ptr, site_stats_t* stats, site_stats_t* unknown_stats) {
    uint8_t* ptr = start;
    while (ptr < free_ptr) {
        uint64_t header = *(uint64_t*)ptr;
        uint8_t type = header & 15;
        uint32_t payload_size = (header >> 4) & 0xFFFFFFFF;
        uint32_t asid = header >> 36;
        
        uint32_t aligned_size = (payload_size + 7) & ~7;
        
        if (type <= 12) {
            if (asid > 0 && asid <= (uint32_t)scheme_allocation_site_count) {
                stats[asid].count++;
                stats[asid].bytes += 8 + aligned_size;
            } else {
                unknown_stats->count++;
                unknown_stats->bytes += 8 + aligned_size;
            }
        }
        ptr += 8 + aligned_size;
    }
}

static int profile_dumped = 0;

void dump_heap_allocation_profile(void) {
    if (profile_dumped) {
        return;
    }
    char* env_profile = getenv("SCHEME16_HEAP_PROFILE");
    if (!env_profile || strcmp(env_profile, "1") != 0) {
        return;
    }
    if (scheme_allocation_sites == NULL || scheme_allocation_site_count == 0) {
        return;
    }
    profile_dumped = 1;
    
    site_stats_t* stats = calloc(scheme_allocation_site_count + 1, sizeof(site_stats_t));
    site_stats_t unknown_stats = {0, 0};
    
    pthread_mutex_lock(&thread_table_mutex);
    for (int i = 0; i < MAX_THREADS; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start && t->nursery_free) {
            scan_profile_region(t->nursery_start, t->nursery_free, stats, &unknown_stats);
        }
    }
    pthread_mutex_unlock(&thread_table_mutex);
    
    scan_profile_region(old_gen_active_start, old_gen_active_free, stats, &unknown_stats);
    
    uint64_t total_count = unknown_stats.count;
    uint64_t total_bytes = unknown_stats.bytes;
    for (int i = 1; i <= scheme_allocation_site_count; i++) {
        total_count += stats[i].count;
        total_bytes += stats[i].bytes;
    }
    
    printf("\n================================================================================\n");
    printf("                       SCHEME16 HEAP ALLOCATION PROFILE                         \n");
    printf("================================================================================\n");
    printf("%-5s %-30s %-12s %-12s %-12s %-8s\n", "ID", "PROCEDURE", "TYPE", "COUNT", "BYTES", "PERCENT");
    printf("--------------------------------------------------------------------------------\n");
    
    for (int i = 0; i < scheme_allocation_site_count; i++) {
        uint32_t id = scheme_allocation_sites[i].id;
        if (stats[id].count > 0) {
            double percent = total_bytes > 0 ? ((double)stats[id].bytes / total_bytes) * 100.0 : 0.0;
            printf("%-5d %-30s %-12s %-12lu %-12lu %-7.2f%%\n",
                   (int)id,
                   scheme_allocation_sites[i].proc_name ? scheme_allocation_sites[i].proc_name : "unknown",
                   scheme_allocation_sites[i].type_name ? scheme_allocation_sites[i].type_name : "unknown",
                   (unsigned long)stats[id].count,
                   (unsigned long)stats[id].bytes,
                   percent);
        }
    }
    
    if (unknown_stats.count > 0) {
        double percent = total_bytes > 0 ? ((double)unknown_stats.bytes / total_bytes) * 100.0 : 0.0;
        printf("%-5s %-30s %-12s %-12lu %-12lu %-7.2f%%\n",
               "-", "system / unknown", "mixed",
               (unsigned long)unknown_stats.count,
               (unsigned long)unknown_stats.bytes,
               percent);
    }
    
    printf("--------------------------------------------------------------------------------\n");
    printf("%-5s %-30s %-12s %-12lu %-12lu %-8s\n",
           "TOTAL", "", "",
           (unsigned long)total_count,
           (unsigned long)total_bytes,
           "100.00%");
    printf("================================================================================\n\n");
    
    free(stats);
}

extern const uint64_t scheme_debug_symbols_count __attribute__((weak));
extern const scheme_debug_symbol_entry_t scheme_debug_symbol_table[] __attribute__((weak));

static int compare_debug_symbol_ptrs(const void* a, const void* b) {
    const scheme_debug_symbol_entry_t* sa = *(const scheme_debug_symbol_entry_t**)a;
    const scheme_debug_symbol_entry_t* sb = *(const scheme_debug_symbol_entry_t**)b;
    if ((uintptr_t)sa->proc_addr < (uintptr_t)sb->proc_addr) return -1;
    if ((uintptr_t)sa->proc_addr > (uintptr_t)sb->proc_addr) return 1;
    return 0;
}

void dump_perf_map(void) {
    char map_path[64];
    snprintf(map_path, sizeof(map_path), "/tmp/perf-%d.map", getpid());
    FILE* f = fopen(map_path, "w");
    if (!f) return;

    if (&scheme_debug_symbols_count != NULL && scheme_debug_symbols_count > 0) {
        scheme_debug_symbol_entry_t** sorted = calloc(scheme_debug_symbols_count, sizeof(scheme_debug_symbol_entry_t*));
        for (uint64_t i = 0; i < scheme_debug_symbols_count; i++) {
            sorted[i] = (scheme_debug_symbol_entry_t*)&scheme_debug_symbol_table[i];
        }
        qsort(sorted, scheme_debug_symbols_count, sizeof(scheme_debug_symbol_entry_t*), compare_debug_symbol_ptrs);

        for (uint64_t i = 0; i < scheme_debug_symbols_count; i++) {
            uintptr_t addr = (uintptr_t)sorted[i]->proc_addr;
            uint64_t size = 0x100;
            if (i + 1 < scheme_debug_symbols_count) {
                uintptr_t next_addr = (uintptr_t)sorted[i + 1]->proc_addr;
                if (next_addr > addr && (next_addr - addr) < 0x10000) {
                    size = next_addr - addr;
                }
            }
            const char* name = sorted[i]->orig_name;
            if (!name || strlen(name) == 0) name = "unknown_scheme_proc";
            fprintf(f, "%lx %lx %s\n", (unsigned long)addr, (unsigned long)size, name);
        }
        free(sorted);
    }
    fclose(f);
}

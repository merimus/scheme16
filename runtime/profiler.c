#include "runtime.h"
#include "profiler.h"
#include "stackmap.h"
#include <sys/time.h>

#define PROF_IP_TABLE_SIZE 16384
#define PROF_PROBE_LIMIT 32

typedef struct {
    void* volatile ip;
    volatile uint64_t count;
} prof_ip_slot_t;

static prof_ip_slot_t prof_ip_table[PROF_IP_TABLE_SIZE];
static volatile uint64_t total_prof_samples = 0;
static volatile uint64_t prof_dropped_samples = 0;
static volatile int profiler_running = 0;

static void scheme_sigprof_handler(int sig, siginfo_t* info, void* ucontext) {
    if (!profiler_running) return;
    ucontext_t* uc = (ucontext_t*)ucontext;
#if defined(__x86_64__)
    void* ip = (void*)uc->uc_mcontext.gregs[REG_RIP];
#else
    void* ip = NULL;
#endif
    if (!ip) return;

    uint64_t val = (uint64_t)ip;
    uint64_t h = (val ^ (val >> 12) ^ (val >> 24)) & (PROF_IP_TABLE_SIZE - 1);
    for (int i = 0; i < PROF_PROBE_LIMIT; i++) {
        uint64_t idx = (h + i) & (PROF_IP_TABLE_SIZE - 1);
        void* slot_ip = prof_ip_table[idx].ip;
        if (slot_ip == ip) {
            __atomic_fetch_add(&prof_ip_table[idx].count, 1, __ATOMIC_RELAXED);
            __atomic_fetch_add(&total_prof_samples, 1, __ATOMIC_RELAXED);
            return;
        }
        if (slot_ip == NULL) {
            void* expected = NULL;
            if (__atomic_compare_exchange_n(&prof_ip_table[idx].ip, &expected, ip,
                                            0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
                __atomic_fetch_add(&prof_ip_table[idx].count, 1, __ATOMIC_RELAXED);
                __atomic_fetch_add(&total_prof_samples, 1, __ATOMIC_RELAXED);
                return;
            } else if (expected == ip) {
                __atomic_fetch_add(&prof_ip_table[idx].count, 1, __ATOMIC_RELAXED);
                __atomic_fetch_add(&total_prof_samples, 1, __ATOMIC_RELAXED);
                return;
            }
        }
    }
    __atomic_fetch_add(&prof_dropped_samples, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(&total_prof_samples, 1, __ATOMIC_RELAXED);
}

intptr_t scheme_start_profiler(void) {
    if (profiler_running) return SCHEME_VOID_VAL;
    memset(prof_ip_table, 0, sizeof(prof_ip_table));
    total_prof_samples = 0;
    prof_dropped_samples = 0;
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
    return SCHEME_VOID_VAL;
}

intptr_t scheme_stop_profiler(void) {
    if (!profiler_running) return SCHEME_VOID_VAL;
    profiler_running = 0;
    struct itimerval timer;
    memset(&timer, 0, sizeof(timer));
    setitimer(ITIMER_PROF, &timer, NULL);
    return SCHEME_VOID_VAL;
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
    fprintf(stderr, "Total Samples: %lu (~%.2f s CPU time)\n\n", (unsigned long)total_prof_samples, (double)total_prof_samples * 0.01);
    
    if (total_prof_samples == 0) {
        fprintf(stderr, "No samples collected.\n");
        fprintf(stderr, "==============================================================================\n\n");
        return SCHEME_VOID_VAL;
    }
    
    #define AGG_HT_SIZE 2048
    prof_sample_node_t* agg_buckets[AGG_HT_SIZE] = {0};
    prof_sample_node_t* list[AGG_HT_SIZE * 2];
    int count = 0;

    for (int i = 0; i < PROF_IP_TABLE_SIZE; i++) {
        void* ip = prof_ip_table[i].ip;
        uint64_t scount = prof_ip_table[i].count;
        if (!ip || scount == 0) continue;

        const char* proc_name = get_procedure_debug_name(ip);
        if (!proc_name) proc_name = "unknown/c-runtime";

        uint64_t hash = 5381;
        for (const char* p = proc_name; *p; p++) {
            hash = ((hash << 5) + hash) + *p;
        }
        uint64_t idx = hash % AGG_HT_SIZE;
        prof_sample_node_t* curr = agg_buckets[idx];
        int found = 0;
        while (curr) {
            if (strcmp(curr->proc_name, proc_name) == 0) {
                curr->count += scount;
                found = 1;
                break;
            }
            curr = curr->next;
        }
        if (!found && count < (AGG_HT_SIZE * 2)) {
            prof_sample_node_t* node = calloc(1, sizeof(prof_sample_node_t));
            if (node) {
                node->proc_name = proc_name;
                node->count = scount;
                node->next = agg_buckets[idx];
                agg_buckets[idx] = node;
                list[count++] = node;
            }
        }
    }

    if (prof_dropped_samples > 0 && count < (AGG_HT_SIZE * 2)) {
        prof_sample_node_t* node = calloc(1, sizeof(prof_sample_node_t));
        if (node) {
            node->proc_name = "overflow/dropped-samples";
            node->count = prof_dropped_samples;
            list[count++] = node;
        }
    }

    qsort(list, count, sizeof(prof_sample_node_t*), compare_prof_nodes);
    
    fprintf(stderr, "%-45s %12s %10s\n", "Procedure Name", "Samples", "Self %");
    fprintf(stderr, "------------------------------------------------------------------------------\n");
    for (int i = 0; i < count; i++) {
        double pct = ((double)list[i]->count / (double)total_prof_samples) * 100.0;
        fprintf(stderr, "%-45s %12lu %9.1f%%\n", list[i]->proc_name, (unsigned long)list[i]->count, pct);
        free(list[i]);
    }
    fprintf(stderr, "==============================================================================\n\n");
    return SCHEME_VOID_VAL;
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
    
    scheme_rt_mutex_lock(&thread_table_mutex);
    for (int i = 0; i < active_thread_count; i++) {
        thread_t* t = active_threads[i];
        if (t && t->initialized && t->nursery_start && t->nursery_free) {
            scan_profile_region(t->nursery_start, t->nursery_free, stats, &unknown_stats);
        }
    }
    scheme_rt_mutex_unlock(&thread_table_mutex);
    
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

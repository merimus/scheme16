#include "runtime.h"
#include "gc.h"
#include "gc_scan.h"
#include "ffi.h"
#include "stackmap.h"
#include "validator.h"
#include "primitives.h"
#include "threads.h"

// Generational Heap structures
__thread uint8_t* nursery_start = NULL;
__thread uint8_t* nursery_end = NULL;
__thread uint8_t* nursery_end_effective = NULL;

uint8_t* old_gen_space1 = NULL;
uint8_t* old_gen_space2 = NULL;
uint64_t old_gen_size = 0;
uint64_t old_gen_max_size = 8ULL * 1024 * 1024 * 1024; // 8GB default max

uint8_t* old_gen_active_start = NULL;
uint8_t* old_gen_active_free = NULL;
uint8_t* old_gen_active_end = NULL;

uint8_t* old_gen_inactive_start = NULL;
uint8_t* old_gen_inactive_end = NULL;

// Card Table & Immix Metadata
uint8_t* gc_card_table = NULL;
uint8_t* gc_card_table_biased = NULL;
uint64_t* gc_obj_start_bitmap = NULL;
uint64_t* gc_mark_bitmap = NULL;
uint64_t gc_card_table_size = 0;
immix_block_t* immix_blocks = NULL;
uint64_t immix_block_count = 0;

static uint64_t immix_current_block = 0;
static uint64_t immix_highest_used_block = 0;
static uint8_t* immix_cursor = NULL;
static uint8_t* immix_limit = NULL;
static uint64_t immix_total_allocated_bytes = 0;

// Worklist for transitive graph scanning
static uint8_t** gc_scan_worklist = NULL;
static uint64_t gc_scan_worklist_head = 0;
static uint64_t gc_scan_worklist_count = 0;
static uint64_t gc_scan_worklist_cap = 0;

// GC Telemetry Counters (SCHEME16_GC_STATS=1)
static int gc_stats_enabled = -1;
static uint64_t gc_stats_minor_count = 0;
static uint64_t gc_stats_major_count = 0;
static double gc_stats_minor_time_ms = 0.0;
static double gc_stats_major_time_ms = 0.0;
static double gc_stats_minor_max_ms = 0.0;
static double gc_stats_major_max_ms = 0.0;
static uint64_t gc_stats_dirty_cards_scanned = 0;
static uint64_t gc_stats_objects_promoted = 0;
static uint64_t gc_stats_objects_marked_in_place = 0;

// Remembered set (legacy compatibility)
__thread intptr_t** remembered_set = NULL;
__thread intptr_t remembered_set_count = 0;
__thread intptr_t remembered_set_capacity = 1048576; // 1M entries default

int gc_verbose = -1;
int gc_validate = -1;
int gc_poison = -1;
int gc_in_major_cycle = 0;
int gc_in_compacting_resize = 0;
int consecutive_high_old_gen_majors = 0;
volatile int old_gen_resize_pending = 0;
uint64_t gc_cycle_count = 0;
volatile int gc_debug = -1;


#include "gc_immix.c"
#include "gc_trace.c"
#include "gc_major.c"
#include "gc_minor.c"

#ifndef THREADS_H
#define THREADS_H

#include "runtime.h"

// Thread table & Mutexes
extern thread_t* active_threads[MAX_THREADS] GUARDED_BY(thread_table_mutex);
extern int active_thread_count GUARDED_BY(thread_table_mutex);
extern thread_t main_thread;
extern scheme_rt_mutex_t thread_table_mutex;

extern sem_t suspend_ack_sem;
extern scheme_rt_mutex_t resume_mutex;
extern pthread_cond_t resume_cond;
extern volatile int gc_in_progress;

// Lifecycle & Registration
void register_thread(thread_t* t);
void deregister_thread(thread_t* t);

// Signals & Cooperative Suspension
void sigsegv_handler(int sig, siginfo_t* info, void* context);
void sigusr1_handler(int sig, siginfo_t* info, void* context);
void check_gc_pending(void);

void scheme_enter_blocking_call(void);
void scheme_exit_blocking_call(void);
void suspend_all_threads(void) ACQUIRES(thread_table_mutex);
void resume_all_threads(void) RELEASES(thread_table_mutex);

// Thread Primitives
void* scheme_thread_entry(void* arg);
intptr_t scheme_thread_make(intptr_t thunk, uint64_t asid);
intptr_t scheme_thread_start(intptr_t thread_obj);
intptr_t scheme_thread_yield(void);
intptr_t scheme_thread_join(intptr_t thread_obj);

// Mutex Primitives
intptr_t scheme_mutex_make(uint64_t asid);
intptr_t scheme_mutex_lock(intptr_t mutex_obj);
intptr_t scheme_mutex_unlock(intptr_t mutex_obj);
intptr_t scheme_sys_mutex_destroy(intptr_t mutex_obj);

// Condition Variable Primitives
intptr_t scheme_sys_condvar_make(uint64_t asid);
intptr_t scheme_sys_condvar_wait(intptr_t cond_obj, intptr_t mutex_obj);
intptr_t scheme_sys_condvar_signal(intptr_t cond_obj);
intptr_t scheme_sys_condvar_broadcast(intptr_t cond_obj);
intptr_t scheme_sys_condvar_destroy(intptr_t cond_obj);

// Native Handle Lifecycle Tracking
void mark_native_handle_live(void* ptr) REQUIRES(thread_table_mutex);
void sweep_native_handles(uint64_t current_cycle) REQUIRES(thread_table_mutex);
void cleanup_all_native_handles(void);

#endif // THREADS_H

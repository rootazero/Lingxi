// Test-only macOS allocation-event counter. Built and injected by run.sh, never linked by SwiftPM.
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// malloc_logger is a libmalloc SPI, resolved at runtime and checked by the probe.
// libmalloc's logger type bits: allocate=2, deallocate=4, has-zone=8.
typedef void (*malloc_logger_fn)(uint32_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uint32_t);
static malloc_logger_fn *logger_slot;
static pthread_t main_thread;
static _Atomic uint64_t allocation_events;
static _Atomic int sampling;
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "The profiler requires lock-free 64-bit counters");

static void count_allocation(uint32_t type, uintptr_t arg1, uintptr_t arg2, uintptr_t arg3,
                             uintptr_t result, uint32_t skip) {
    (void)arg1;
    (void)arg2;
    (void)arg3;
    (void)skip;
    if ((type & 2) && result && atomic_load_explicit(&sampling, memory_order_relaxed)
        && pthread_equal(pthread_self(), main_thread)) {
        atomic_fetch_add_explicit(&allocation_events, 1, memory_order_relaxed);
    }
}

__attribute__((constructor)) static void install_counter(void) {
    const char *enabled = getenv("LINGXI_EXPRESSION_ALLOCATIONS");
    if (!enabled || strcmp(enabled, "1") != 0 || !pthread_main_np()) return;
    logger_slot = (malloc_logger_fn *)dlsym(RTLD_DEFAULT, "malloc_logger");
    // Refuse to replace another profiler or to manufacture measurements when SPI is absent.
    if (!logger_slot || *logger_slot) {
        logger_slot = NULL;
        return;
    }
    main_thread = pthread_self();
    *logger_slot = count_allocation;
}

__attribute__((visibility("default"))) int32_t lingxi_alloc_begin(void) {
    if (!logger_slot || *logger_slot != count_allocation || !pthread_equal(pthread_self(), main_thread)
        || atomic_load_explicit(&sampling, memory_order_relaxed)) return -1;
    atomic_store_explicit(&allocation_events, 0, memory_order_relaxed);
    atomic_store_explicit(&sampling, 1, memory_order_relaxed);
    return 0;
}

__attribute__((visibility("default"))) uint64_t lingxi_alloc_end(void) {
    int was_sampling = atomic_exchange_explicit(&sampling, 0, memory_order_relaxed);
    if (!was_sampling || !logger_slot || *logger_slot != count_allocation
        || !pthread_equal(pthread_self(), main_thread)) return UINT64_MAX;
    return atomic_load_explicit(&allocation_events, memory_order_relaxed);
}

__attribute__((destructor)) static void uninstall_counter(void) {
    atomic_store_explicit(&sampling, 0, memory_order_relaxed);
    if (logger_slot && *logger_slot == count_allocation) *logger_slot = NULL;
}

#ifdef LINGXI_ALLOCATION_PROBE
#include <stdio.h>

static _Atomic int worker_phase;
static void *other_thread(void *unused) {
    (void)unused;
    while (atomic_load_explicit(&worker_phase, memory_order_acquire) != 1) {}
    void *pointer = malloc(256);
    free(pointer);
    atomic_store_explicit(&worker_phase, 2, memory_order_release);
    return NULL;
}

static int expect(const char *name, uint64_t expected) {
    uint64_t actual = lingxi_alloc_end();
    printf("%s: expected=%llu actual=%llu\n", name, (unsigned long long)expected,
           (unsigned long long)actual);
    return actual == expected ? 0 : 1;
}

int main(void) {
    int failed = 0;
    if (lingxi_alloc_begin() != 0) {
        fputs("malloc_logger unavailable, occupied, or not installed\n", stderr);
        return 2;
    }
    failed += expect("empty interval", 0);
    if (lingxi_alloc_begin() != 0) return 2;
    void *pointer = malloc(256);
    if (!pointer) return 2;
    failed += expect("malloc", 1);
    if (lingxi_alloc_begin() != 0) return 2;
    free(pointer);
    failed += expect("free", 0);
    if (lingxi_alloc_begin() != 0) return 2;
    pointer = calloc(4, 256);
    if (!pointer) return 2;
    failed += expect("calloc", 1);
    if (lingxi_alloc_begin() != 0) return 2;
    pointer = realloc(pointer, 2048);
    if (!pointer) return 2;
    failed += expect("realloc (counts an allocation event)", 1);
    free(pointer);
    // Create/join outside the interval so pthread setup allocations are excluded.
    // The worker waits until the main thread opens the interval.
    pthread_t worker;
    if (pthread_create(&worker, NULL, other_thread, NULL) != 0) return 2;
    if (lingxi_alloc_begin() != 0) return 2;
    atomic_store_explicit(&worker_phase, 1, memory_order_release);
    while (atomic_load_explicit(&worker_phase, memory_order_acquire) != 2) {}
    failed += expect("worker allocation excluded", 0);
    pthread_join(worker, NULL);
    return failed ? 1 : 0;
}
#endif

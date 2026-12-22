#ifndef CVOLTGUARD_ATOMICS_H
#define CVOLTGUARD_ATOMICS_H

#include <stdint.h>
#include <stdatomic.h>

static inline uint64_t vg_atomic_load_acquire_u64(const volatile uint64_t *ptr) {
    return atomic_load_explicit((const _Atomic uint64_t *)ptr, memory_order_acquire);
}

static inline void vg_atomic_store_release_u64(volatile uint64_t *ptr, uint64_t val) {
    atomic_store_explicit((_Atomic uint64_t *)ptr, val, memory_order_release);
}

static inline void vg_atomic_fence_acquire(void) {
    atomic_thread_fence(memory_order_acquire);
}

static inline void vg_atomic_fence_release(void) {
    atomic_thread_fence(memory_order_release);
}

#endif /* CVOLTGUARD_ATOMICS_H */

#pragma once

#include "xuanhui-hub.h"
#include "settings-policy.h"

// The power task, Wi-Fi worker and NimBLE host share one absolute deadline.
// Callers serialize these small transitions. No radio or NVS calls under lock.
typedef struct {
    int64_t deadline_us;
    uint32_t generation;
    xh_pair_state_t state;
    bool granted, with_ap;
} xh_pair_mode_t;

static inline void pair_end(xh_pair_mode_t *p)
{
    p->state = XH_PAIR_IDLE;
    p->granted = false;
    p->with_ap = false;
    p->deadline_us = 0;
}

static inline void pair_expire(xh_pair_mode_t *p, int64_t now_us)
{
    if (now_us >= p->deadline_us) pair_end(p);
}

static inline bool pair_open(xh_pair_mode_t *p, int64_t now_us, bool with_ap)
{
    if (p->granted || p->state != XH_PAIR_IDLE) return false;
    if (!++p->generation) ++p->generation;
    p->deadline_us = now_us + 180000000;
    p->state = XH_PAIR_OPEN;
    p->with_ap = with_ap;
    return true;
}

static inline bool pair_begin(xh_pair_mode_t *p, int64_t press_ms, unsigned held_ms)
{
    if (press_ms < SW1_BOOT_GUARD_MS || held_ms < SW1_PAIR_MIN_MS ||
        held_ms > SW1_PAIR_MAX_MS) return false;
    return pair_open(p, (press_ms + held_ms) * 1000, true);
}

static inline uint32_t pair_reserve(xh_pair_mode_t *p, int64_t now_us)
{
    pair_expire(p, now_us);
    if (p->state != XH_PAIR_OPEN) return 0;
    p->state = XH_PAIR_PENDING;
    return p->generation;
}

static inline void pair_answer(xh_pair_mode_t *p, int64_t now_us, bool accept)
{
    pair_expire(p, now_us);
    if (p->state != XH_PAIR_PENDING) return;
    if (!accept) {
        pair_end(p);
        return;
    }
    // Stop the light effect and AP immediately. Only the selected connection
    // can finish bonding, never beyond the original three-minute deadline.
    p->state = XH_PAIR_IDLE;
    p->with_ap = false;
    p->granted = true;
    if (p->deadline_us > now_us + 30000000) p->deadline_us = now_us + 30000000;
}

static inline int pair_result(xh_pair_mode_t *p, int64_t now_us, uint32_t id)
{
    pair_expire(p, now_us);
    if (!id || id != p->generation) return -1;
    if (p->granted) return 1;
    return p->state == XH_PAIR_PENDING ? 0 : -1;
}

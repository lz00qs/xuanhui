#pragma once

#include "board.h"
#include "light.h"

enum {
    WHEEL_DEBOUNCE_MS = 30, WHEEL_LONG_MS = 600, WHEEL_K_PER_SEC = 500,
    WHEEL_TAP_PCT = 5, WHEEL_REPEAT_MS = 400, WHEEL_STEP_MS = 80,
};

typedef struct {
    light_target_t intent;
    unsigned active, taps, holds, left, right, repeats, conflicts;
    int last_direction; // +1 colder, -1 warmer, 0 before the first hold.
    unsigned held_ms, release_ms, worst_release_ms;
    bool blocked, adjusting;
} wheel_report_t;

typedef struct {
    wheel_report_t report;
    unsigned raw, stable;
    uint8_t min_pct, max_pct; // Zero-initialized controllers use 1–100.
    int64_t edge_ms[3], pressed_ms, next_repeat_ms, up_since, last_ms;
    int64_t applied_k;
    bool initialized, at_limit;
} wheel_t;

// Single writer. Time and observed levels are supplied by the caller.
void wheel_scan(wheel_t *s, light_target_t *intent, unsigned keys, int64_t now_ms);
void wheel_cancel(wheel_t *s);

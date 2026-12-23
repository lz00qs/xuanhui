#pragma once

#include "board.h"
#include "light.h"

enum {
    SW2_DEBOUNCE_MS = 30, SW2_LONG_MS = 600, SW2_K_PER_SEC = 500,
    SW2_TAP_PCT = 5, SW2_REPEAT_MS = 400, SW2_STEP_MS = 80,
};

typedef struct {
    light_target_t intent;
    unsigned active, taps, holds, left, right, repeats, conflicts;
    int last_direction; // +1 colder, -1 warmer, 0 before the first hold.
    unsigned held_ms, release_ms, worst_release_ms;
    bool blocked, adjusting;
} sw2_report_t;

typedef struct {
    sw2_report_t report;
    unsigned raw, stable;
    uint8_t min_pct, max_pct; // Zero-initialized controllers use 1–100.
    int64_t edge_ms[3], pressed_ms, next_repeat_ms, up_since, last_ms;
    int64_t applied_k;
    bool initialized, at_limit;
} sw2_t;

// Single writer. Time and observed levels are supplied by the caller.
void sw2_scan(sw2_t *s, light_target_t *intent, unsigned keys, int64_t now_ms);
void sw2_cancel(sw2_t *s);

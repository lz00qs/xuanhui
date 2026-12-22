#pragma once

#include "power-control.h"

// This file and all of its callers are exclusive to the fixture build.
typedef enum {
    BENCH_NONE, BENCH_STOP, BENCH_BOOST, BENCH_COOL2, BENCH_WARM2, BENCH_COOL10, BENCH_WARM10,
    BENCH_MIX, BENCH_SWEEP, BENCH_REVERSE, BENCH_LOCAL, BENCH_HINTS, BENCH_MODE_COUNT
} bench_mode_t;

typedef enum { BENCH_IDLE, BENCH_ARMED, BENCH_SETTLE, BENCH_LIT, BENCH_FAULT } bench_state_t;

typedef struct {
    bench_mode_t mode;
    int64_t issued_ms;
    uint16_t standby_mv;  // Operator's C34 reading with EN low. Never a measured VBUS.
} bench_command_t;

typedef struct {
    bench_state_t state;
    bench_mode_t mode;
    const char *result;
    unsigned completed, starts;
    bool ready, saw_en, both_seen, zero_tail;
    bool reset_inhibited;  // Once a rehearsal is armed, persists to reboot.
    unsigned cancel_keys;
    uint16_t standby_mv, seen_warm, seen_cool, peak_total, changes;
    int64_t arm_until, en_ms, pwm_ms;
} bench_report_t;

typedef struct {
    bench_report_t report;
    light_control_t light;
    uint16_t last_warm, last_cool;
    pd_sample_t source;
    pd_state_t pd_state;
    bool tracking, pressed;
    int64_t stable_since, keys_since, pressed_at, released_at, cooldown_until;
    int64_t enabled_at, lit_at;
} bench_t;

const char *bench_mode_name(bench_mode_t mode);
const char *bench_state_name(bench_state_t state);
bool bench_allowed(const bench_report_t *r, bench_command_t cmd);
void bench_step(bench_t *b, power_report_t *p, const pd_status_t *pd,
                bench_command_t cmd, bench_keys_t keys, int64_t now);

// Implemented by the power task integration.
bool bench_guard_start(unsigned ms);
bool bench_guard_stop(void);
bool bench_submit(bench_command_t cmd);
void bench_snapshot(bench_report_t *report);

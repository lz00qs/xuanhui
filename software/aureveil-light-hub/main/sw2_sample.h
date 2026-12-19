#pragma once

#include "power_control.h"

// With gamma 2.2 and a full-period ceiling, keep 1% at the same 342 counts.
// Off is independent and always commands zero to both channels.
#define SW2_CURVE_BASE_COUNTS 318U
#define SW2_MIN_SOURCE_MW 36000U

// Only linked for the original 8-board prototype.
typedef struct {
    bool tracking;
    int64_t stable_since, enabled_at, guard_ms;
    pd_sample_t source;
    uint16_t requested_mv;
    pd_state_t evidence;
} sw2_sample_t;

// Return false to consume the current gesture and clear the power intent.
// Never restart after a trip without another physical gesture.
bool sw2_sample_step(sw2_sample_t *s, power_control_t *ctl, const pd_status_t *pd,
                     light_target_t target, bool stop, int64_t now);
bool sw2_sample_latch_pending(const power_report_t *p);
bool sample_guard_start(void);
bool sample_guard_refresh(void);
bool sample_guard_stop(void);

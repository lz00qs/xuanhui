#pragma once

#include "power_control.h"

// Only linked for the original 8-board prototype.
typedef struct {
    bool tracking;
    int64_t stable_since, enabled_at, guard_ms;
    pd_sample_t source;
    pd_state_t evidence;
} sw2_sample_t;

// Return false to consume the current gesture and clear the power intent.
// Never restart after a trip without another physical gesture.
bool sw2_sample_step(sw2_sample_t *s, power_control_t *ctl, const pd_status_t *pd,
                     light_target_t target, bool stop, int64_t now);
bool sample_guard_start(void);
bool sample_guard_refresh(void);
bool sample_guard_stop(void);

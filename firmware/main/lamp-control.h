#pragma once

#include "power-control.h"

// With gamma 2.2 and a full-period ceiling, keep 1% at the same 342 counts.
// Off is independent and always commands zero to both channels.
#define XH_LAMP_CURVE_BASE_COUNTS 318U

typedef struct {
    bool tracking, ota_paused, indicating, hint_failed;
    float hint_pct;
    int64_t stable_since, enabled_at, guard_ms, resume_until;
    pd_sample_t source;
    uint16_t requested_mv;
    pd_state_t evidence;
    lamp_input_t lamp_input;
} lamp_control_t;

typedef enum {
    SAMPLE_NORMAL, SAMPLE_STOP, SAMPLE_OTA_PAUSE, SAMPLE_WEB_START, SAMPLE_HINT
} lamp_control_mode_t;

// Admission uses the last complete control tick. A new Web start must also
// pass the next tick's live checks before the controller releases EN.
bool lamp_control_web_ready(const power_report_t *p, const wheel_t *keys,
                          xh_operation_t owner, int64_t now);

// Return false to consume the current gesture and clear the power intent.
// A recognized PD transition may restart under the new budget.
bool lamp_control_step(lamp_control_t *s, power_control_t *ctl, const pd_status_t *pd,
                     light_target_t target, lamp_input_t input, lamp_control_mode_t mode, int64_t now);
bool lamp_control_latch_pending(const power_report_t *p);
bool sample_guard_start(void);
bool sample_guard_refresh(void);
bool sample_guard_stop(void);

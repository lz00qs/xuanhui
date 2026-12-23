#pragma once

#include "power-control.h"

// With gamma 2.2 and a full-period ceiling, keep 1% at the same 342 counts.
// Off is independent and always commands zero to both channels.
#define XH_SW2_CURVE_BASE_COUNTS 318U

// Only linked for the original 8-board prototype.
typedef struct {
    bool tracking, ota_paused;
    int64_t stable_since, enabled_at, guard_ms, resume_until;
    pd_sample_t source;
    uint16_t requested_mv;
    pd_state_t evidence;
    lamp_input_t lamp_input;
} sw2_sample_t;

typedef enum { SAMPLE_NORMAL, SAMPLE_STOP, SAMPLE_OTA_PAUSE, SAMPLE_WEB_START } sw2_sample_mode_t;

// Admission uses the last complete control tick. A new Web start must also
// pass the next tick's live checks before the controller releases EN.
bool sw2_sample_web_ready(const power_report_t *p, const sw2_t *keys,
                          xh_operation_t owner, int64_t now);

// Return false to consume the current gesture and clear the power intent.
// A recognized PD transition may restart under the new budget.
bool sw2_sample_step(sw2_sample_t *s, power_control_t *ctl, const pd_status_t *pd,
                     light_target_t target, lamp_input_t input, sw2_sample_mode_t mode, int64_t now);
bool sw2_sample_latch_pending(const power_report_t *p);
bool sample_guard_start(void);
bool sample_guard_refresh(void);
bool sample_guard_stop(void);

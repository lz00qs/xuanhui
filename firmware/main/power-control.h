#pragma once

#include "board.h"
#include "light.h"
#include "wheel.h"
#include "settings-policy.h"

enum {
    POWER_TICK_MS = 10, POWER_STABLE_MS = 400, POWER_SLEW_COUNTS = 128,
    POWER_RETRY_MS = 500, POWER_MAX_BACKOFF = 4, POWER_HEALTHY_MS = 2000,
};

typedef enum {
    POWER_IDLE, POWER_WAIT, POWER_STARTING, POWER_RAMP, POWER_RUNNING,
    POWER_EN_LOST, POWER_BACKOFF, POWER_BOARD_FAULT,
} power_state_t;

typedef struct {
    wheel_report_t wheel;
    reset_report_t reset;
    light_frame_t light;
    power_request_t request;
    power_limit_t limit;
    power_state_t state;
    board_feedback_t feedback;     // Sampled before this cycle's commands.
    bool feedback_valid, released;
    uint16_t warm, cool;           // Last command. For PDM, rounded period averages.
    uint32_t commanded_mw;
    int64_t updated_ms, pd_sample_ms;
    pd_state_t pd_state;
    unsigned ota_generation;      // Nonzero only for a tick under the update lock.
#ifdef XH_8S_SAMPLE
    uint32_t sample_offer_mw; // Nominal requested profile, never measured power.
    uint32_t sample_budget_mw;
    uint16_t sample_pwm_cap;
    bool sample_source_ready;
    // Verified register samples since boot. No inferred optical or power data.
    unsigned latch_checks, latch_max_ms;
    unsigned min_warm, min_cool, peak_total;
#endif
} power_report_t;

typedef struct {
    light_control_t light;
    power_report_t report;
    int64_t stable_after, released_at, retry_after;
    uint16_t rise_ceiling;
    unsigned retries;
} power_control_t;

// One step, one writer. The caller provides a fresh PD snapshot each time.
void power_step(power_control_t *ctl, const power_config_t *cfg, const pd_status_t *pd,
                power_request_t request, int64_t now_ms);
void power_light_step(power_control_t *ctl, const power_config_t *cfg, const pd_status_t *pd,
                      light_target_t target, int64_t now_ms);
void power_hint_step(power_control_t *ctl, const power_config_t *cfg, const pd_status_t *pd,
                     light_target_t intent, bool pulse, int64_t now_ms);
#ifdef XH_8S_OUTPUT
bool power_bench_output(power_report_t *report, power_request_t request);
#endif
bool power_off_confirmed(const power_report_t *r, int64_t request_sample_ms);
bool power_output_off(const power_report_t *r);
const char *power_state_name(power_state_t state);

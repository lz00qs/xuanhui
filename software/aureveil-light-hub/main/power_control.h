#pragma once

#include "board.h"
#include "power_policy.h"

enum {
    POWER_TICK_MS = 10, POWER_STABLE_MS = 400, POWER_SLEW_COUNTS = 128,
    POWER_RETRY_MS = 500, POWER_MAX_BACKOFF = 4, POWER_HEALTHY_MS = 2000,
};

typedef enum {
    POWER_IDLE, POWER_WAIT, POWER_STARTING, POWER_RAMP, POWER_RUNNING,
    POWER_EN_LOST, POWER_BACKOFF, POWER_BOARD_FAULT,
} power_state_t;

typedef struct {
    power_request_t request;
    power_limit_t limit;
    power_state_t state;
    board_feedback_t feedback;     // Sampled before this cycle's commands.
    bool feedback_valid, released;
    uint16_t warm, cool;           // Last successfully issued commands.
    uint32_t commanded_mw;
    int64_t updated_ms, pd_sample_ms;
    pd_state_t pd_state;
} power_report_t;

typedef struct {
    power_report_t report;
    int64_t stable_after, released_at, retry_after;
    uint16_t rise_ceiling;
    unsigned retries;
} power_control_t;

// One step, one writer. The caller provides a fresh PD snapshot each time.
void power_step(power_control_t *ctl, const power_config_t *cfg, const pd_status_t *pd,
                power_request_t request, int64_t now_ms);
bool power_off_confirmed(const power_report_t *r, int64_t request_sample_ms);
const char *power_state_name(power_state_t state);

#pragma once

#include "pd_policy.h"

enum {
    POWER_PERIOD = 8192, POWER_PPM = 1000000, POWER_HEADROOM_PCT = 10,
    POWER_PROFILE_COUNT = 5, LAMP_INPUT_MAX_MW = 1000000,
};

typedef struct {
    uint32_t full_mw, idle_mw; // Declared USB input at full output and standby.
    uint8_t min_pct, max_pct;  // User brightness targets, independent of PD limits.
} lamp_input_t;

// Old records and power-only C initializers omit both limits.
static inline lamp_input_t lamp_input_defaults(lamp_input_t input)
{
    if (!input.min_pct && !input.max_pct) {
        input.min_pct = 1;
        input.max_pct = 100;
    }
    return input;
}

bool lamp_input_valid(lamp_input_t input);
uint16_t lamp_pwm_cap(lamp_input_t input, uint32_t budget_mw);

// The original user intent survives limiting. Linear requests are post-mix,
// in fractions of a period (0..8192). Only the SW2 sample permits DC duty.
typedef struct {
    bool on;
    uint16_t brightness_pct, cct_k;
    uint16_t warm, cool;
} power_request_t;

// One row per fixed PDO voltage. Only approve after measuring at the USB
// input, including single-channel peak current, thermal and EN startup tests.
typedef struct {
    uint16_t nominal_mv, safe_mv, board_ma, efficiency_permille;
    uint32_t continuous_mw, system_mw, warm_full_mw, cool_full_mw;
    uint16_t warm_min, cool_min, boost_settle_ms;
    bool verified;
} power_profile_t;

typedef struct {
    uint16_t cable_ma;
    power_profile_t profiles[POWER_PROFILE_COUNT];
} power_config_t;

typedef enum {
    POWER_OK, POWER_OFF, POWER_NO_PD, POWER_STALE, POWER_OVER_CURRENT,
    POWER_NO_FLOOR, POWER_UNCALIBRATED, POWER_INVALID, POWER_NO_BUDGET,
    POWER_LIMITED, POWER_PHASE_LIMIT, POWER_MIN_PULSE,
    POWER_FIXTURE, POWER_SAMPLE_SOURCE, POWER_SAMPLE_STABLE, POWER_SAMPLE_ACTIVE,
    POWER_LAMP_INPUT_UNSET, POWER_LAMP_INPUT_LIMITED,
} power_reason_t;

typedef struct {
    power_reason_t reason;
    power_profile_t model; // Conservative envelope of plausible profiles.
    uint16_t cap_ma, warm, cool;
    uint32_t input_mw, led_mw, need_mw, scale_ppm, output_mw;
} power_limit_t;

power_limit_t power_limit(const power_config_t *config, const pd_status_t *pd,
                          power_request_t request, int64_t now_ms);
const char *power_reason_name(power_reason_t reason);
// Returns false for an unsafe pair, including pulses below the proven minimum.
bool power_check_pair(const power_limit_t *limit, uint16_t warm, uint16_t cool,
                      uint32_t *estimated_mw);

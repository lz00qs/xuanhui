#pragma once

#include "power-policy.h"

// Percentages are perceptual. Kelvin is a target, not a sensor reading.
enum {
    LIGHT_WARM_K = 2700, LIGHT_COOL_K = 5000,
    LIGHT_DEFAULT_PCT = 50, LIGHT_DEFAULT_K = 4000,
    LIGHT_ON_MS = 350, LIGHT_OFF_MS = 300, LIGHT_ADJUST_MS = 180,
};
#define XH_LIGHT_DEFAULT_TARGET { .brightness_pct = LIGHT_DEFAULT_PCT, .cct_k = LIGHT_DEFAULT_K }

typedef struct {
    bool on;
    uint16_t brightness_pct, cct_k;
    bool follow_cct, follow_pct; // Track continuous input without restarting the main fade.
    int64_t brightness_until_ms; // Transient interpolation deadline, not a saved preference.
} light_target_t;

// Zero means omitted for the two strictly positive parameters.
typedef struct {
    bool set_on, on;
    unsigned brightness, cct_k;
} light_patch_t;

bool light_same(light_target_t a, light_target_t b);
bool light_patch(light_target_t *target, light_patch_t patch);

typedef struct {
    float gamma, warm_k, cool_k, warm_flux, cool_flux;
} light_curve_t;
extern const light_curve_t light_curve;

typedef struct {
    light_target_t target;
    float level_pct, cct_k;
    bool fading, waiting;
    uint16_t warm, cool; // Post-gamma counts before the power limiter.
} light_frame_t;

typedef struct {
    light_frame_t frame;
    uint16_t commanded_warm, commanded_cool;
    uint16_t read_warm, read_cool;
    bool read_valid, en;
    uint32_t scale_ppm;
    power_reason_t reason;
    int64_t updated_ms;
} light_snapshot_t;

// Thread-safe intent API. Setters do not change the other fields or touch LEDs.
bool light_set_power(bool on);
bool light_toggle(void);
bool light_set_brightness(unsigned percent);
bool light_set_cct(unsigned kelvin);
void light_snapshot(light_snapshot_t *out);

// Combined post-gamma counts. A zero range selects the standard curve.
typedef struct {
    unsigned base, ceiling;
} light_range_t;

// Deterministic core shared by production, host tests and the timed fixture.
typedef struct {
    light_frame_t frame;
    float from_level, from_k;
    int64_t start_ms;
    unsigned duration_ms;
    float tracked_pct;
    int64_t tracked_ms;
    light_range_t range;
} light_control_t;

typedef enum { LIGHT_POWER, LIGHT_TOGGLE, LIGHT_BRIGHTNESS, LIGHT_CCT } light_op_t;
bool light_change(light_target_t *target, light_op_t op, unsigned value);
bool light_adjust(light_target_t *target, light_op_t op, unsigned value);
power_request_t light_mix(const light_curve_t *curve, float percent, float kelvin,
                          unsigned warm_min, unsigned cool_min);
power_request_t light_mix_range(const light_curve_t *curve, float percent, float kelvin,
                                unsigned warm_min, unsigned cool_min, light_range_t range);
power_request_t light_tick(light_control_t *ctx, light_target_t target, int64_t now,
                           bool ready, unsigned warm_min, unsigned cool_min,
                           unsigned applied_total);
bool light_selftest(void);

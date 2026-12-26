#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

// HPOINT is a position within a period. A DC duty can span the whole period.
#define XH_BOARD_PWM_PERIOD (1U << 13)
#define XH_BOARD_PWM_MAX (XH_BOARD_PWM_PERIOD - 1U)
#define XH_BOARD_PWM_HZ 2000
#define XH_BOARD_BUTTON_SCAN_MS 10
#define XH_BOARD_PD_SCL GPIO_NUM_8
#define XH_BOARD_PD_SDA GPIO_NUM_3
#define XH_BOARD_WARM_DIM GPIO_NUM_10
#define XH_BOARD_COOL_DIM GPIO_NUM_7

// Call once, before NVS and Wi-Fi. Output calls belong to a single control task.
esp_err_t board_init(void);
#ifndef XH_LOAD_BENCH
typedef struct {
    uint16_t total;
    uint8_t density; // Number of minimum pulses per 16 carrier periods, 0 when inactive.
    bool weak_warm;
} pdm_plan_t;
typedef struct {
    pdm_plan_t plan;
    uint32_t cycles, pulses, late, mismatches;
    uint32_t pad_checks, pad_faults, fault_mask;
    uint32_t sample_retries;
    uint16_t fault_first, fault_last, fault_warm, fault_cool;
    bool fault_isr;
} pdm_report_t;
esp_err_t board_set_pdm(pdm_plan_t plan);
#endif
typedef struct {
    uint32_t warm, cool;
    bool en;
#ifndef XH_LOAD_BENCH
    pdm_report_t pdm;
#endif
} board_feedback_t;
esp_err_t board_feedback(board_feedback_t *out);

// Only the power controller may drive the outputs after board_init().
esp_err_t board_off(void);
esp_err_t board_set_pwm(uint32_t warm, uint32_t cool);

// Release only with both DIMs at zero. EN is a line level, not power good.
esp_err_t board_release_en(void);
esp_err_t board_read_en(bool *high);

// Active-high sample in product order. The separate scan only logs edges.
enum { WHEEL_LEFT = 1, WHEEL_MIDDLE = 2, WHEEL_RIGHT = 4, WHEEL_MASK = 7, BOARD_BOOT = 8 };
unsigned board_keys(void);
void board_scan_buttons(int64_t now_us);

// Combined duty of both phase-separated channels. The one-shot fixture
// retains its own 10% limit.
#ifndef XH_LOAD_BENCH
enum {
    BENCH_MAX_TOTAL = XH_BOARD_PWM_PERIOD,
    // Round up to a whole LEDC count. Use the lamp DIM minimum pulse width.
    XH_LAMP_MIN_PULSE_US = 5,
    BENCH_MIN_COUNTS = (XH_LAMP_MIN_PULSE_US * XH_BOARD_PWM_HZ * XH_BOARD_PWM_PERIOD + 999999) / 1000000,
};
#else
enum { BENCH_MAX_TOTAL = 819, BENCH_MIN_COUNTS = 163 };
#endif
#ifdef XH_LOAD_BENCH
typedef unsigned bench_keys_t;
enum { KEYS_UP = 0, KEY_MIDDLE = WHEEL_MIDDLE, KEY_OTHER = BOARD_BOOT };
#endif

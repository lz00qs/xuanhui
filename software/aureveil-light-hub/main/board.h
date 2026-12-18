#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

// Use only the 13-bit count range, excluding the full-period endpoint.
#define BOARD_PWM_MAX ((1U << 13) - 1U)
#define BOARD_BUTTON_SCAN_MS 10
#define BOARD_PD_SCL GPIO_NUM_8
#define BOARD_PD_SDA GPIO_NUM_3

// Call once, before NVS and Wi-Fi. Output calls belong to a single control task.
esp_err_t board_init(void);
typedef struct {
    uint32_t warm, cool;
    bool en;
} board_feedback_t;
esp_err_t board_feedback(board_feedback_t *out);

// Only the power controller may drive the outputs after board_init().
esp_err_t board_off(void);
esp_err_t board_set_pwm(uint32_t warm, uint32_t cool);

// Release only with both DIMs at zero. EN is a line level, not power good.
esp_err_t board_release_en(void);
esp_err_t board_read_en(bool *high);

// Active-high sample in product order. The separate scan only logs edges.
enum { SW2_LEFT = 1, SW2_MIDDLE = 2, SW2_RIGHT = 4, SW2_MASK = 7, BOARD_BOOT = 8 };
unsigned board_keys(void);
void board_scan_buttons(int64_t now_us);

#if defined(HUB_LOAD_BENCH) || defined(HUB_SW2_SAMPLE)
#define HUB_8S_OUTPUT 1
// Combined duty of both phase-separated channels. Never apply the 50%
// sample ceiling to the one-shot 10% bench image or to production.
enum { BENCH_MIN_COUNTS = 163 };
#ifdef HUB_SW2_SAMPLE
enum { BENCH_MAX_TOTAL = (BOARD_PWM_MAX + 1) / 2 };
#else
enum { BENCH_MAX_TOTAL = 819 };
#endif
#endif
#ifdef HUB_LOAD_BENCH
typedef unsigned bench_keys_t;
enum { KEYS_UP = 0, KEY_MIDDLE = SW2_MIDDLE, KEY_OTHER = BOARD_BOOT };
#endif

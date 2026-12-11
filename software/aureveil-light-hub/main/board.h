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

// Called by the button task with monotonic time. No light control in stage 1.
void board_scan_buttons(int64_t now_us);

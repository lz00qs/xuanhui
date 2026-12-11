#pragma once
#include <stdint.h>
#include "esp_err.h"

enum { LEDC_CHANNEL_0, LEDC_CHANNEL_1, LEDC_TIMER_0, LEDC_LOW_SPEED_MODE,
       LEDC_USE_XTAL_CLK, LEDC_TIMER_13_BIT = 13 };
typedef struct {
    int speed_mode, timer_num, duty_resolution, freq_hz, clk_cfg;
} ledc_timer_config_t;
typedef struct {
    int speed_mode, timer_sel, duty, hpoint, channel, gpio_num;
    struct { unsigned output_invert; } flags;
} ledc_channel_config_t;

esp_err_t ledc_timer_config(const ledc_timer_config_t *timer);
esp_err_t ledc_channel_config(const ledc_channel_config_t *channel);
uint32_t ledc_get_freq(int mode, int timer);
uint32_t ledc_get_duty(int mode, int channel);
esp_err_t ledc_set_duty(int mode, int channel, uint32_t duty);
esp_err_t ledc_set_duty_with_hpoint(int mode, int channel, uint32_t duty, uint32_t hpoint);
int ledc_get_hpoint(int mode, int channel);
esp_err_t ledc_update_duty(int mode, int channel);

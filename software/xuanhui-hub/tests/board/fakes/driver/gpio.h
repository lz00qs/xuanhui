#pragma once
#include <stdint.h>
#include "esp_err.h"

typedef int gpio_num_t;
enum { GPIO_NUM_0, GPIO_NUM_1, GPIO_NUM_2, GPIO_NUM_6 = 6, GPIO_NUM_7, GPIO_NUM_9 = 9, GPIO_NUM_10 };
enum { GPIO_MODE_INPUT = 1, GPIO_MODE_OUTPUT, GPIO_MODE_INPUT_OUTPUT_OD,
       GPIO_PULLUP_ENABLE, GPIO_PULLDOWN_ONLY };
typedef struct {
    uint64_t pin_bit_mask;
    int mode, pull_up_en, pull_down_en, intr_type;
} gpio_config_t;

esp_err_t gpio_config(const gpio_config_t *config);
esp_err_t gpio_input_enable(gpio_num_t pin);
esp_err_t gpio_set_level(gpio_num_t pin, uint32_t level);
esp_err_t gpio_set_direction(gpio_num_t pin, int mode);
esp_err_t gpio_set_pull_mode(gpio_num_t pin, int pull);
int gpio_get_level(gpio_num_t pin);
esp_err_t gpio_pullup_en(gpio_num_t pin);
esp_err_t gpio_pullup_dis(gpio_num_t pin);

#pragma once

#include "pdm.h"

// The board driver owns LEDC channels 0/1 on low-speed timer 0. Only
// switch between the IDF duty setters and this backend with the IRQ off.
esp_err_t pdm_ledc_init(void);
void pdm_ledc_stop(void);
void pdm_ledc_start(pdm_plan_t plan);
bool pdm_ledc_read(board_feedback_t *out);

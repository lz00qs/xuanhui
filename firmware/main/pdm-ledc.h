#pragma once

#include "pdm.h"

// The board driver owns LEDC channels 0/1 on low-speed timer 0. Only
// switch between the IDF duty setters and this backend with the IRQ off.
esp_err_t pdm_ledc_init(void);
// A trip between task feedback and the next command forbids both rearming
// the carrier interrupt and handing the outputs back to the duty setters.
bool pdm_ledc_stop(void);
bool pdm_ledc_start(pdm_plan_t plan);
bool pdm_ledc_read(board_feedback_t *out);

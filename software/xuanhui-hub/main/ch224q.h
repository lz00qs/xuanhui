#pragma once

#include "esp_err.h"
#include "pd-policy.h"

// Single owner: the PD task. No generic register-write interface.
esp_err_t ch224q_sample(pd_sample_t *sample);
esp_err_t ch224q_request(uint16_t mv);

#pragma once

#include "power_control.h"

esp_err_t power_start(void);
// Stage 4 will submit post-mix linear counts here. No hardware access by callers.
void power_submit(power_request_t request);
void power_snapshot(power_report_t *report);
bool power_selftest(power_limit_t *result);
esp_err_t power_wait_off(int64_t request_sample_ms);

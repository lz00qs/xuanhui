#pragma once

#include "power-control.h"

esp_err_t power_start(void);
void power_snapshot(power_report_t *report);
// The output and its supply come from the same tick. The latest requested
// target may already be newer, including immediately after a slider write.
typedef struct {
    light_target_t target;
    uint64_t version, applied_version;
    power_report_t output;
    pd_status_t supply;
    bool fixture;
#ifndef XH_LOAD_BENCH
    bool web_start_ready;
    uint8_t min_pct, max_pct;
#endif
} light_view_t;

bool power_light_view(const light_patch_t *patch, light_view_t *out);
#ifndef XH_LOAD_BENCH
bool power_identify(void);
#endif
bool power_selftest(power_limit_t *result);
esp_err_t power_wait_idle(unsigned ota_generation);
esp_err_t power_wait_off(int64_t request_sample_ms);

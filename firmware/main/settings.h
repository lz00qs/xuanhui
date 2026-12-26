#pragma once

#include "settings-store.h"

typedef struct {
    preference_t stored;
    pref_source_t source;
    bool pending;
    unsigned writes, failures;
    unsigned ota_generation;
    esp_err_t ota_result;
} settings_report_t;

esp_err_t settings_init(void);
// Startup only. No workers or radios are required to authorize a fresh reset.
void settings_boot_recovery(void);
void settings_snapshot(settings_report_t *out);
esp_err_t settings_start(void);
esp_err_t settings_wait_ota(unsigned generation);
#ifndef XH_LOAD_BENCH
lamp_input_t settings_lamp_input(void);
esp_err_t settings_set_lamp_input(lamp_input_t input);
#endif

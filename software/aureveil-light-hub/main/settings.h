#pragma once

#include "settings_store.h"

typedef struct {
    preference_t stored;
    pref_source_t source;
    bool pending;
    unsigned writes, failures;
} settings_report_t;

void settings_init(void);
void settings_snapshot(settings_report_t *out);
esp_err_t settings_start(void);

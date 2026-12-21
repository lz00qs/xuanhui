#pragma once

#include "esp_err.h"
#include <stddef.h>
#include "nvs.h"
#include "settings_policy.h"

typedef enum { PREF_MISSING, PREF_VALID, PREF_INVALID } pref_source_t;

esp_err_t settings_open(preference_t *out, pref_source_t *source);
esp_err_t settings_write(preference_t value);
esp_err_t settings_write_ota(preference_t value);
lamp_input_t settings_read_lamp_input(void);
esp_err_t settings_write_lamp_input(lamp_input_t input);
esp_err_t settings_network_commit(nvs_handle_t net, const void *candidate, size_t size);
esp_err_t settings_erase(void);
esp_err_t settings_clear_namespace(const char *space);

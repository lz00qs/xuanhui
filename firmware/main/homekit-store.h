#pragma once

#include "esp_err.h"
#include "homekit-policy.h"

esp_err_t homekit_store_init(bool *enabled);
bool homekit_store_english(void);
esp_err_t homekit_store_language(bool english);
esp_err_t homekit_store_setup(homekit_setup_t *out);
esp_err_t homekit_store_enable(bool enabled);
esp_err_t homekit_store_unpair(void);
void homekit_store_drain(void);
bool homekit_store_healthy(void);

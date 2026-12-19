#pragma once
#include "esp_err.h"
enum { ESP_INTR_FLAG_IRAM = 1, ESP_INTR_FLAG_LEVEL1 = 2 };
esp_err_t esp_intr_alloc(int source, int flags, void (*fn)(void *), void *arg, void *handle);

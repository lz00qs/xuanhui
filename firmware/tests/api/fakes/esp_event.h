#pragma once
#include "esp_err.h"
#define ESP_EVENT_DECLARE_BASE(name) extern const char *name
#define ESP_EVENT_DEFINE_BASE(name) const char *name = #name

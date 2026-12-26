#pragma once

#include <assert.h>
#include <stdint.h>
#include "esp_err.h"
#include "esp_log.h"

enum { ESP_ERR_NO_MEM = 10, ESP_ERR_TIMEOUT };
#undef esp_err_to_name
#define esp_err_to_name(err) ((void)(err), "injected error")
#define ESP_ERROR_CHECK(expr) assert((expr) == ESP_OK)
#define ESP_LOGW ESP_LOGI
typedef unsigned TickType_t;
#define xTaskGetTickCount() 0
#define xTaskDelayUntil(wake, ms) do { (void)(wake); assert(0); } while (0)
esp_err_t esp_ota_mark_app_invalid_rollback_and_reboot(void);
esp_err_t esp_ota_mark_app_valid_cancel_rollback(void);

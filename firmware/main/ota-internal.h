#pragma once

#include <stdbool.h>
#include "esp_app_desc.h"
#include "esp_app_format.h"
#include "esp_err.h"

enum { XH_OTA_RECEIVE_US = 600000000 };

typedef struct {
    esp_image_header_t image;
    esp_image_segment_header_t segment;
    esp_app_desc_t app;
} ota_header_t;

bool xh_developer_enabled(void);

// Callers must hold XH_UPDATING before checking readiness or writing a slot.
bool xh_ota_header_valid(const ota_header_t *header);
esp_err_t xh_ota_prepare(void);

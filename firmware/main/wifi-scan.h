#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

enum { XH_SCAN_LIMIT = 20 };
typedef struct {
    char ssid[33];
    int8_t rssi;
    bool locked;
} network_ap_t;

// The caller owns the radio (including across the gaps between APSTA scans).
esp_err_t xh_wifi_scan(network_ap_t aps[XH_SCAN_LIMIT], uint16_t *count, bool ap_active);

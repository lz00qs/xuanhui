#pragma once

// Isolated ESP32-C3 lab only, after NVS, power and network initialization.
void ble_lab_start(void);

#ifdef XH_SCAN_ADV_CONTROL
#include <stdbool.h>
#include "esp_err.h"

// Single caller (USB or HTTPD, selected at build time). Does not alter bonds.
esp_err_t ble_lab_ab_set_advertising(bool enabled);
#endif

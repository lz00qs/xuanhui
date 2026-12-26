#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

#define WIFI_ACTIVE_SCAN_MAX_DEFAULT_TIME 120
#define WIFI_PASSIVE_SCAN_DEFAULT_TIME 360
#define WIFI_SCAN_HOME_CHANNEL_DWELL_DEFAULT_TIME 30
enum { WIFI_SCAN_TYPE_ACTIVE, WIFI_SCAN_TYPE_PASSIVE };
enum { WIFI_AUTH_OPEN, WIFI_AUTH_WPA2_PSK };

typedef struct {
    uint8_t *ssid, *bssid;
    uint8_t channel;
    bool show_hidden;
    int scan_type;
    struct { struct { uint32_t min, max; } active; uint32_t passive; } scan_time;
    uint8_t home_chan_dwell_time;
    struct { uint16_t ghz_2_channels; uint32_t ghz_5_channels; } channel_bitmap;
    bool coex_background_scan;
} wifi_scan_config_t;

typedef struct {
    uint8_t bssid[6], ssid[33];
    int8_t rssi;
    int authmode;
} wifi_ap_record_t;

esp_err_t esp_wifi_scan_start(const wifi_scan_config_t *config, bool block);
esp_err_t esp_wifi_scan_stop(void);
esp_err_t esp_wifi_scan_get_ap_num(uint16_t *n);
esp_err_t esp_wifi_scan_get_ap_records(uint16_t *n, wifi_ap_record_t *out);
esp_err_t esp_wifi_clear_ap_list(void);

#include "wifi-scan.h"
#include <stdlib.h>
#include <string.h>
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "scan-diag.h"
#include "settings-policy.h"
#ifdef XH_BLE_CONTROL
#include "xuanhui-hub.h"
#endif

enum {
    // ESP32-C3 only has 2.4 GHz. The driver filters these candidates against
    // the regulatory domain, including passive scans under the AUTO policy.
    LAST_2G_CHANNEL = 14,
    AP_HOME_MS = 150,
    AP_SCAN_BUDGET_US = 10000000,
};

typedef struct {
    network_ap_t *aps;
    uint8_t bssid[XH_SCAN_LIMIT][6];
    unsigned n;
} scan_results_t;

static void copy_ap(network_ap_t *ap, const wifi_ap_record_t *record)
{
    memcpy(ap->ssid, record->ssid, sizeof(ap->ssid) - 1);
    ap->ssid[sizeof(ap->ssid) - 1] = '\0';
    ap->rssi = record->rssi;
    ap->locked = record->authmode != WIFI_AUTH_OPEN;
}

static void retain_ap(scan_results_t *out, const wifi_ap_record_t *record)
{
    // A BSS can be heard in more than one segment. Keep its strongest record,
    // without collapsing distinct BSSIDs that share a network name.
    for (unsigned i = 0; i < out->n; ++i) {
        if (memcmp(out->bssid[i], record->bssid, sizeof(record->bssid))) continue;
        if (out->aps[i].rssi >= record->rssi) return;
        unsigned after = --out->n - i;
        memmove(out->aps + i, out->aps + i + 1, after * sizeof(*out->aps));
        memmove(out->bssid + i, out->bssid + i + 1, after * sizeof(*out->bssid));
        break;
    }
    unsigned pos = 0;
    while (pos < out->n && out->aps[pos].rssi >= record->rssi) pos++;
    if (pos == XH_SCAN_LIMIT) return;
    if (out->n < XH_SCAN_LIMIT) out->n++;
    for (unsigned i = out->n - 1; i > pos; --i) {
        out->aps[i] = out->aps[i - 1];
        memcpy(out->bssid[i], out->bssid[i - 1], sizeof(*out->bssid));
    }
    copy_ap(&out->aps[pos], record);
    memcpy(out->bssid[pos], record->bssid, sizeof(*out->bssid));
}

static esp_err_t clear_scan_list(uint16_t n)
{
    scan_diag_mark("ap-clear-begin", ESP_OK, n);
    esp_err_t err = esp_wifi_clear_ap_list();
    scan_diag_mark("ap-clear-end", err, n);
    (void)n;
    return err;
}

static esp_err_t scan_batch(const wifi_scan_config_t *config, scan_results_t *out)
{
    esp_err_t err = esp_wifi_scan_start(config, true);
    if (err != ESP_OK) {
        scan_diag_mark("scan-start-failed", err, 0);
        if (err == ESP_ERR_WIFI_TIMEOUT) {
            // The blocking wait can time out with a scan still in flight.
            esp_err_t stopped = esp_wifi_scan_stop();
            scan_diag_mark("scan-stop", stopped, 0);
            (void)stopped;
            clear_scan_list(0);
        }
        return ESP_ERR_INVALID_STATE; // Preserve the HTTP conflict response.
    }

    uint16_t n = 0;
    scan_diag_sample("ap-count-begin", ESP_OK, 0);
    err = esp_wifi_scan_get_ap_num(&n);
    scan_diag_mark("ap-count-end", err, n);
    if (n > XH_SCAN_LIMIT) n = XH_SCAN_LIMIT;
    wifi_ap_record_t *records = NULL;
    if (err == ESP_OK && n) {
        scan_diag_mark("ap-alloc-begin", ESP_OK, n);
        records = malloc(n * sizeof(*records));
        scan_diag_mark("ap-alloc-end", records ? ESP_OK : ESP_ERR_NO_MEM, n);
        // Only the batch API guarantees RSSI order and frees the whole SDK list.
        if (records) {
            scan_diag_sample("ap-read-begin", ESP_OK, n);
            err = esp_wifi_scan_get_ap_records(&n, records);
            scan_diag_mark("ap-read-end", err, n);
        } else err = ESP_ERR_NO_MEM;
    }
    if (!records || err != ESP_OK) {
        esp_err_t cleared = clear_scan_list(n);
        if (err == ESP_OK) err = cleared;
    } else if (config) {
        for (unsigned i = 0; i < n; ++i) retain_ap(out, &records[i]);
    } else {
        for (unsigned i = 0; i < n; ++i) copy_ap(&out->aps[i], &records[i]);
        out->n = n;
    }
    free(records); // Do not retain full SDK records across segments or JSON encoding.
    return err == ESP_OK || err == ESP_ERR_NO_MEM ? err : ESP_FAIL;
}

static esp_err_t scan_apsta(scan_results_t *out)
{
    int64_t deadline = esp_timer_get_time() + AP_SCAN_BUDGET_US;
    wifi_scan_config_t config = {
        .scan_type = WIFI_SCAN_TYPE_ACTIVE,
        .scan_time = {
            .active.max = WIFI_ACTIVE_SCAN_MAX_DEFAULT_TIME,
            .passive = WIFI_PASSIVE_SCAN_DEFAULT_TIME,
        },
        .home_chan_dwell_time = WIFI_SCAN_HOME_CHANNEL_DWELL_DEFAULT_TIME,
    };
    for (unsigned ch = 1; ch <= LAST_2G_CHANNEL; ++ch) {
        if (xh_operation() != XH_NORMAL) return ESP_ERR_INVALID_STATE;
#ifdef XH_BLE_CONTROL
        // A cancelled or expired AP must not wait for all remaining channels.
        if (!network_pair_ap()) return ESP_ERR_INVALID_STATE;
#endif
        // Budget checked between segments; does not interrupt a blocking SDK call.
        if (esp_timer_get_time() >= deadline) return ESP_FAIL;
        // channel=0 plus one bitmap bit requests a single channel without
        // overriding the driver's country rules or default dwell times.
        config.channel_bitmap.ghz_2_channels = 1U << ch;
        scan_diag_mark("channel-start", ESP_OK, ch);
        esp_err_t err = scan_batch(&config, out);
        if (err != ESP_OK) {
            scan_diag_mark("channel-failed", err, ch);
            return err;
        }
        // Once this scan returns, leave a window for SoftAP traffic and beacons
        // at home before going off-channel again. Keep BLE advertising as-is.
        if (ch < LAST_2G_CHANNEL) vTaskDelay(pdMS_TO_TICKS(AP_HOME_MS) + 1);
    }
    return esp_timer_get_time() < deadline ? ESP_OK : ESP_FAIL;
}

esp_err_t xh_wifi_scan(network_ap_t aps[XH_SCAN_LIMIT], uint16_t *count, bool ap_active)
{
    *count = 0;
    scan_results_t out = {.aps = aps};
    scan_diag_sample("wifi-start", ESP_OK, 0);
    esp_err_t err = ap_active ? scan_apsta(&out) : scan_batch(NULL, &out);
    if (err == ESP_OK && xh_operation() != XH_NORMAL) err = ESP_ERR_INVALID_STATE;
    scan_diag_mark("wifi-done", err, 0);
    if (err == ESP_OK) {
        // Match the existing limit: take the strongest 20, then omit empty SSIDs.
        for (unsigned i = 0; i < out.n; ++i) {
            if (aps[i].ssid[0]) aps[(*count)++] = aps[i];
        }
    }
    return err;
}

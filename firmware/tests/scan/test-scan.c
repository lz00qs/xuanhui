#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "settings-policy.h"
#include "wifi-scan.h"

enum { CHANNELS = 14, BATCH_MAX = 24 };
static struct {
    wifi_ap_record_t records[BATCH_MAX];
    uint16_t n;
} batches[CHANNELS + 1]; // Batch 0 is the STA all-channel scan.
static struct {
    unsigned starts, reads, clears, stops, gaps, ch;
    unsigned fail_at;
    esp_err_t start_err, count_err, read_err, clear_err;
    bool expecting_ap, list, fail_alloc, reset_on_gap;
    void *allocation;
    int64_t now, drain_at, scan_us;
    xh_operation_t op;
} fake;

static void begin(bool expecting_ap)
{
    memset(batches, 0, sizeof(batches));
    memset(&fake, 0, sizeof(fake));
    fake.expecting_ap = expecting_ap;
    fake.scan_us = 100000;
}

static void fixture(unsigned ch, uint8_t id, const char *ssid, int8_t rssi, bool locked)
{
    assert(batches[ch].n < BATCH_MAX);
    wifi_ap_record_t *r = &batches[ch].records[batches[ch].n++];
    r->bssid[5] = id;
    size_t len = strlen(ssid);
    assert(len < sizeof(r->ssid));
    memcpy(r->ssid, ssid, len);
    r->rssi = rssi;
    r->authmode = locked ? WIFI_AUTH_WPA2_PSK : WIFI_AUTH_OPEN;
}

int64_t esp_timer_get_time(void) { return fake.now; }
xh_operation_t xh_operation(void) { return fake.op; }

void vTaskDelay(unsigned ticks)
{
    assert(fake.expecting_ap && !fake.list && !fake.allocation);
    assert(fake.gaps + 1 == fake.starts);
    assert(ticks * TICK_MS >= 150 + TICK_MS);
    fake.gaps++;
    fake.now += (int64_t)ticks * TICK_MS * 1000;
    if (fake.reset_on_gap) fake.op = XH_RESETTING;
}

esp_err_t esp_wifi_scan_start(const wifi_scan_config_t *config, bool block)
{
    assert(block && !fake.list && !fake.allocation && fake.op == XH_NORMAL);
    fake.starts++;
    assert(fake.starts == fake.gaps + 1);
    if (fake.expecting_ap) {
        assert(config && fake.starts <= CHANNELS);
        if (fake.starts > 1) assert(fake.now - fake.drain_at >= 150000);
        fake.ch = fake.starts;
        assert(config->channel == 0 && config->channel_bitmap.ghz_2_channels == (1U << fake.ch));
        assert(!config->channel_bitmap.ghz_5_channels && !config->ssid && !config->bssid);
        assert(!config->show_hidden && !config->coex_background_scan && config->scan_type == WIFI_SCAN_TYPE_ACTIVE);
        assert(config->scan_time.active.min == 0 && config->scan_time.active.max == 120);
        assert(config->scan_time.passive == 360 && config->home_chan_dwell_time == 30);
    } else assert(!config && fake.starts == 1);
    fake.now += fake.scan_us;
    esp_err_t err = fake.starts == fake.fail_at ? fake.start_err : ESP_OK;
    fake.list = err == ESP_OK || err == ESP_ERR_WIFI_TIMEOUT;
    return err;
}

esp_err_t esp_wifi_scan_stop(void)
{
    assert(fake.list && fake.start_err == ESP_ERR_WIFI_TIMEOUT);
    fake.stops++;
    return ESP_OK;
}

esp_err_t esp_wifi_scan_get_ap_num(uint16_t *n)
{
    assert(fake.list);
    if (fake.starts == fake.fail_at && fake.count_err) return fake.count_err;
    *n = batches[fake.ch].n;
    return ESP_OK;
}

esp_err_t esp_wifi_scan_get_ap_records(uint16_t *n, wifi_ap_record_t *out)
{
    assert(fake.list && *n > 0 && *n <= XH_SCAN_LIMIT && *n <= batches[fake.ch].n);
    assert(out == fake.allocation);
    fake.reads++;
    if (fake.starts == fake.fail_at && fake.read_err) return fake.read_err;
    memcpy(out, batches[fake.ch].records, *n * sizeof(*out));
    fake.drain_at = fake.now;
    fake.list = false;
    return ESP_OK;
}

esp_err_t esp_wifi_clear_ap_list(void)
{
    assert(fake.list);
    fake.clears++;
    if (fake.starts == fake.fail_at && fake.clear_err) return fake.clear_err;
    fake.drain_at = fake.now;
    fake.list = false;
    return ESP_OK;
}

void *scan_test_alloc(size_t n)
{
    assert(fake.list && !fake.allocation);
    unsigned expected = batches[fake.ch].n;
    if (expected > XH_SCAN_LIMIT) expected = XH_SCAN_LIMIT;
    assert(n == expected * sizeof(wifi_ap_record_t));
    if (fake.starts == fake.fail_at && fake.fail_alloc) return NULL;
    fake.allocation = malloc(n);
    assert(fake.allocation);
    return fake.allocation;
}

void scan_test_free(void *p)
{
    assert(p == fake.allocation);
    free(p);
    fake.allocation = NULL;
}

static void test_segmented_merge(void)
{
    network_ap_t aps[XH_SCAN_LIMIT];
    uint16_t n;
    begin(true);
    // SDK batches are descending RSSI. Include both more than 20 on one channel
    // and a stronger BSSID arriving after the output list has already filled.
    fixture(1, 1, "", -20, false);
    for (unsigned id = 2; id <= BATCH_MAX; ++id) fixture(1, id, "same name", -30 - (int)id, false);
    fixture(6, 25, "first tie", -24, true);
    fixture(6, 3, "updated", -26, true);
    fixture(6, 2, "weaker duplicate", -40, true);
    fixture(11, 26, "second tie", -24, false);
    fixture(14, 27, "12345678901234567890123456789012", -19, false);
    assert(xh_wifi_scan(aps, &n, true) == ESP_OK);
    assert(fake.starts == CHANNELS && fake.gaps == CHANNELS - 1 && fake.reads == 4);
    assert(fake.clears == CHANNELS - fake.reads && !fake.list && !fake.allocation);
    assert(n == XH_SCAN_LIMIT - 1); // The empty SSID was inside the cap, not returned.
    assert(strlen(aps[0].ssid) == 32 && aps[0].rssi == -19);
    assert(!strcmp(aps[1].ssid, "first tie") && aps[1].locked);
    assert(!strcmp(aps[2].ssid, "second tie") && !aps[2].locked);
    assert(!strcmp(aps[3].ssid, "updated") && aps[3].rssi == -26 && aps[3].locked);
    assert(!strcmp(aps[4].ssid, "same name") && aps[4].rssi == -32 && !aps[4].locked);
    assert(aps[n - 1].rssi == -47);
    for (unsigned i = 1; i < n; ++i) assert(aps[i - 1].rssi >= aps[i].rssi);
}

static void test_sta_single_scan(void)
{
    network_ap_t aps[XH_SCAN_LIMIT];
    uint16_t n;
    begin(false);
    fixture(0, 1, "", -25, false);
    fixture(0, 2, " open ", -25, false);
    fixture(0, 3, "locked", -28, true);
    assert(xh_wifi_scan(aps, &n, false) == ESP_OK);
    assert(fake.starts == 1 && fake.reads == 1 && !fake.clears && !fake.gaps);
    assert(n == 2 && !strcmp(aps[0].ssid, " open ") && !aps[0].locked && aps[1].locked);
    begin(true);
    assert(xh_wifi_scan(aps, &n, true) == ESP_OK && n == 0);
    assert(fake.starts == CHANNELS && fake.clears == CHANNELS);
}

static void fail_second(esp_err_t expected, unsigned clears, bool list_left)
{
    network_ap_t aps[XH_SCAN_LIMIT];
    uint16_t n = 123;
    fixture(1, 1, "not returned on error", -20, false);
    fake.fail_at = 2;
    assert(xh_wifi_scan(aps, &n, true) == expected && n == 0);
    assert(fake.starts == 2 && fake.gaps == 1 && fake.clears == clears && !fake.allocation);
    assert(fake.list == list_left);
}

static void test_error_cleanup(void)
{
    begin(true);
    fake.start_err = ESP_FAIL;
    fail_second(ESP_ERR_INVALID_STATE, 0, false);

    begin(true);
    fake.start_err = ESP_ERR_WIFI_TIMEOUT;
    fail_second(ESP_ERR_INVALID_STATE, 1, false);
    assert(fake.stops == 1);

    begin(true);
    fake.count_err = ESP_ERR_INVALID_STATE;
    fail_second(ESP_FAIL, 1, false);

    begin(true);
    fake.clear_err = ESP_FAIL;
    fail_second(ESP_FAIL, 1, true);

    begin(true);
    fixture(2, 2, "batch", -40, false);
    fake.fail_alloc = true;
    fail_second(ESP_ERR_NO_MEM, 1, false);
    assert(fake.reads == 1);

    begin(true);
    fixture(2, 2, "batch", -40, false);
    fake.read_err = ESP_ERR_NO_MEM;
    fail_second(ESP_ERR_NO_MEM, 1, false);
    assert(fake.reads == 2);
}

static void test_stop_between_segments(void)
{
    network_ap_t aps[XH_SCAN_LIMIT];
    uint16_t n;
    begin(true);
    fake.reset_on_gap = true;
    assert(xh_wifi_scan(aps, &n, true) == ESP_ERR_INVALID_STATE && n == 0);
    assert(fake.starts == 1 && fake.gaps == 1 && !fake.list);

    begin(true);
    fake.scan_us = 11000000;
    assert(xh_wifi_scan(aps, &n, true) == ESP_FAIL && n == 0);
    assert(fake.starts == 1 && !fake.list);
}

int main(void)
{
    test_segmented_merge();
    test_sta_single_scan();
    test_error_cleanup();
    test_stop_between_segments();
    puts("Wi-Fi scan: APSTA scheduling, STA fallback, merge, cleanup and cancellation passed");
    return 0;
}

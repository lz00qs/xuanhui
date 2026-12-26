#include "driver.h"
#include <setjmp.h>
#include <stdio.h>
#include "ble-control.h"
#include "settings-policy.h"
#include "settings-store.h"
#include "xuanhui-hub.h"

// Drive the real worker one iteration at a time, at its queue wait boundary.
static void (*worker)(void *);
static void (*step)(unsigned);
static jmp_buf complete;
static const char *scenario;
static unsigned tick, retry_count, clear_count, writes, reads;
static unsigned fail_starts, fail_stop, fail_mode;
static int mode, auth;
static bool running, queued, verified_empty;
static int64_t now = 10000000;
static EventBits_t bits;
static xh_ble_status_t ble = {.available = true};
static xh_config_t queue, config = {.ssid = "known", .admin.digest = {1}};
static uint8_t flags;
static bool have_admin;

static bool is(const char *s) { return !strcmp(scenario, s); }
static bool ap_on(void) { return running && mode == WIFI_MODE_APSTA; }
static void open_window(void) { network_button_release(now / 1000 - 3500, 3500); }
static void done(void) { longjmp(complete, 1); }

static void test_radio(unsigned n)
{
    switch (n) {
    case 0:
        assert(!running && reads == 2);
        break; // Initial STA start failed.
    case 1:
        assert(running && !ap_on());
        fail_starts = 2;
        open_window();
        break;
    case 2: case 3:
        assert(!running && !network_pair_ap() && !network_setup_allowed());
        break; // Reprogrammed AP, driver still stopped.
    case 4:
        assert(ap_on() && auth == WIFI_AUTH_OPEN && network_setup_allowed());
        now += 180000000;
        assert(!network_pair_ap() && !network_setup_allowed() && !network_claim_ota());
        fail_mode = fail_stop = 1;
        break;
    case 5:
        assert(ap_on() && !network_claim_ota());
        fail_mode = 1;
        break;
    case 6:
        assert(!running && network_claim_ota()); // Fallback stop.
        xh_ota_failed();
        break;
    case 7:
        assert(running && !ap_on());
        done();
    default: assert(0);
    }
}

static void test_first_wifi(unsigned n)
{
    switch (n) {
    case 0:
        ble.available = false;
        verified_empty = true;
        assert(!network_setup_allowed());
        open_window();
        break;
    case 1:
        assert(ap_on() && auth == WIFI_AUTH_OPEN && network_setup_allowed());
        ble.incomplete_bonds = true;
        assert(!network_setup_allowed());
        ble.incomplete_bonds = false;
        ble.bonds = 1;
        assert(!network_setup_allowed());
        ble.bonds = 0;
        verified_empty = false;
        assert(!network_setup_allowed() && !network_submit(&config, false));
        break;
    case 2: assert(!ap_on()); break;
    case 3:
        assert(ap_on() && auth == WIFI_AUTH_WPA2_PSK && !network_setup_allowed());
        network_pair_cancel();
        break;
    case 4:
        assert(!ap_on() && !network_setup_allowed());
        done();
    default: assert(0);
    }
}

static void test_pairing(unsigned n)
{
    static uint32_t ticket;
    switch (n) {
    case 0:
        ble.available = false;
        open_window();
        break;
    case 1:
        assert(retry_count && !network_setup_allowed());
        assert(!ap_on() || auth == WIFI_AUTH_WPA2_PSK);
        ble.available = true;
        break;
    case 2: break; // Replace the recovery profile after BLE sync.
    case 3:
        assert(ap_on() && auth == WIFI_AUTH_OPEN && network_setup_allowed());
        ticket = network_pair_request();
        assert(ticket && !network_submit(&config, false));
        network_pair_decide(true);
        assert(network_pair_state() == XH_PAIR_IDLE && network_pair_granted());
        assert(!network_claim_ota() && !network_setup_allowed());
        network_pair_finish(ticket, true);
        ble.bonds = 1;
        assert(!network_pair_granted() && !network_claim_ota());
        break;
    case 4:
        assert(!ap_on() && network_claim_ota());
        xh_ota_failed();
        open_window();
        break;
    case 5:
        assert(ap_on() && auth == WIFI_AUTH_WPA2_PSK && !network_setup_allowed());
        ticket = network_pair_request();
        network_pair_decide(true);
        assert(network_pair_granted());
        open_window();
        assert(network_pair_granted());
        now += 30000000;
        assert(!network_pair_granted() && network_pair_result(ticket) < 0);
        break;
    case 6:
        assert(!ap_on());
        done();
    default: assert(0);
    }
}

static void test_clear(unsigned n)
{
    switch (n) {
    case 0:
        assert(network_admin_set());
        ble.bonds = 4;
        open_window();
        assert(!network_pair_clear_bonds());
        break;
    case 1:
        assert(ap_on() && auth == WIFI_AUTH_WPA2_PSK);
        ble.bonds = 5;
        assert(network_pair_request());
        assert(!network_pair_clear_bonds());
        network_pair_decide(false);
        open_window();
        assert(network_pair_clear_bonds());
        assert(!clear_count && !network_claim_ota() && !network_submit(&config, true));
        assert(network_pair_state() == XH_PAIR_IDLE);
        break;
    case 2:
        assert(clear_count == 1 && !ap_on() && !ble.bonds && network_admin_set());
        assert(network_claim_ota());
        xh_ota_failed();
        ble.incomplete_bonds = true;
        open_window();
        assert(network_pair_clear_bonds());
        break;
    case 3:
        assert(clear_count == 2 && !ble.incomplete_bonds);
        open_window();
        ble.bonds = 5;
        now += 180000000;
        assert(!network_pair_clear_bonds());
        done();
    default: assert(0);
    }
}

static void test_restore(unsigned n)
{
    network_status_t status;
    network_status(&status);
    switch (n) {
    case 0:
        assert(!running && !network_lan_enabled());
        open_window();
        break;
    case 1:
        assert(ap_on() && auth == WIFI_AUTH_WPA2_PSK && !network_setup_allowed());
        assert(network_submit(&config, true) && xh_operation() == XH_SWITCHING);
        assert(!network_pair_request());
        break;
    case 2:
        assert(xh_operation() == XH_NORMAL && network_lan_enabled());
        assert(!status.connecting && status.configured && status.ip[0]);
        assert(!ap_on() && running && network_pair_state() == XH_PAIR_IDLE);
        assert(!flags && writes == 2);
        done();
    default: assert(0);
    }
}

static void test_reset(unsigned n)
{
    switch (n) {
    case 0:
        open_window();
        break;
    case 1:
        assert(ap_on() && network_setup_allowed() && xh_claim(XH_RESETTING));
        fail_stop = 1;
        break;
    case 2:
        assert(ap_on() && !network_setup_allowed());
        break;
    case 3:
        assert(!running && !network_pair_ap() && xh_operation() == XH_RESETTING);
        done();
    default: assert(0);
    }
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    scenario = argv[1];
    if (is("radio")) { step = test_radio; fail_starts = 1; }
    if (is("pairing")) step = test_pairing;
    if (is("first-wifi")) step = test_first_wifi;
    if (is("clear")) { step = test_clear; have_admin = true; }
    if (is("restore")) { step = test_restore; have_admin = true; flags = 1; }
    if (is("reset")) step = test_reset;
    esp_err_t err = network_start();
    if (!step) {
        assert(err != ESP_OK && !worker && !running && !writes && !network_setup_allowed());
    } else {
        assert(err == ESP_OK && worker);
        if (!setjmp(complete)) worker(NULL);
    }
    printf("network %s passed\n", scenario);
}

void xh_ble_status(xh_ble_status_t *out) { *out = ble; }
bool xh_ble_store_empty(void) { return verified_empty; }
void xh_ble_retry(void) { ++retry_count; }
esp_err_t xh_ble_clear_local(void)
{
    ++clear_count;
    assert(xh_operation() == XH_NORMAL && !network_pair_clear_bonds());
    open_window();
    assert(network_pair_state() == XH_PAIR_IDLE);
    assert(!network_claim_ota() && !network_submit(&config, true) && !network_set_ble(false));
    ble.bonds = 0;
    ble.incomplete_bonds = false;
    return ESP_OK;
}

void capture_log(const char *format, ...) {}
void vTaskDelay(unsigned ms) { now += (int64_t)ms * 1000; }
int64_t esp_timer_get_time(void) { return now; }
int xTaskCreate(void (*f)(void *), const char *name, unsigned stack, void *arg, int prio, void *handle)
{
    worker = f;
    return pdPASS;
}
QueueHandle_t xQueueCreate(unsigned slots, size_t size) { return &queue; }
void xQueueReset(QueueHandle_t q) { queued = false; }
int xQueueSend(QueueHandle_t q, const void *data, unsigned ms)
{
    assert(!queued);
    queue = *(const xh_config_t *)data;
    return queued = true;
}
int xQueueReceive(QueueHandle_t q, void *data, unsigned ms)
{
    vTaskDelay(ms);
    step(tick++);
    if (!queued) return pdFALSE;
    queued = false;
    memcpy(data, &queue, sizeof(queue));
    return pdTRUE;
}
EventGroupHandle_t xEventGroupCreate(void) { return &bits; }
EventBits_t xEventGroupWaitBits(EventGroupHandle_t g, EventBits_t mask, bool clear, bool all, unsigned ms)
{
    EventBits_t found = bits & mask;
    if (!found) vTaskDelay(ms);
    if (clear) bits &= ~found;
    return found;
}

esp_err_t nvs_open(const char *name, int op, nvs_handle_t *h) { *h = 7; return ESP_OK; }
esp_err_t nvs_commit(nvs_handle_t h) { return ESP_OK; }
esp_err_t nvs_set_u8(nvs_handle_t h, const char *key, uint8_t v)
{
    assert(!strcmp(key, "xh_access"));
    ++writes;
    flags = v;
    return ESP_OK;
}
esp_err_t nvs_get_u8(nvs_handle_t h, const char *key, uint8_t *v)
{
    if (is("access-type")) return ESP_ERR_NVS_TYPE_MISMATCH;
    *v = is("access-conflict") ? 3 : flags;
    return ESP_OK;
}
esp_err_t nvs_set_blob(nvs_handle_t h, const char *key, const void *v, size_t n)
{
    ++writes;
    return ESP_OK;
}
esp_err_t nvs_get_blob(nvs_handle_t h, const char *key, void *v, size_t *n)
{
    if (!strcmp(key, "xh_maintenance")) {
        if (is("maintenance-type")) return ESP_ERR_NVS_TYPE_MISMATCH;
        if (is("maintenance-short")) --*n;
        memset(v, 7, *n);
        return ESP_OK;
    }
    assert(!strcmp(key, "xh_network"));
    ++reads;
    if (is("radio") && reads == 1) return ESP_FAIL;
    if (is("network-type")) return ESP_ERR_NVS_TYPE_MISMATCH;
    if (is("network-long")) return ESP_ERR_NVS_INVALID_LENGTH;
    if (is("network-short")) { --*n; return ESP_OK; }
    if (is("network-string")) { memset(v, 'x', *n); return ESP_OK; }
    if (!have_admin) return ESP_ERR_NVS_NOT_FOUND;
    memcpy(v, &config, *n);
    return ESP_OK;
}
esp_err_t settings_network_commit(nvs_handle_t h, const void *data, size_t n)
{
    assert(xh_operation() == XH_SWITCHING);
    ++writes;
    return ESP_OK;
}
void esp_fill_random(void *data, size_t n) { memset(data, 7, n); }
void hex_encode(const uint8_t *data, size_t n, char *out) { memset(out, '7', 2*n); out[2*n] = 0; }

esp_err_t esp_wifi_start(void)
{
    assert(!running);
    if (fail_starts) { --fail_starts; return ESP_FAIL; }
    running = true;
    return ESP_OK;
}
esp_err_t esp_wifi_stop(void)
{
    assert(running);
    if (fail_stop) { --fail_stop; return ESP_FAIL; }
    running = false;
    return ESP_OK;
}
esp_err_t esp_wifi_set_mode(int m)
{
    if (fail_mode) { --fail_mode; return ESP_FAIL; }
    mode = m;
    return ESP_OK;
}
esp_err_t esp_wifi_set_config(int iface, const wifi_config_t *cfg)
{
    if (iface == WIFI_IF_AP) {
        assert(mode == WIFI_MODE_APSTA && !running);
        auth = cfg->ap.authmode;
    } else assert(running);
    return ESP_OK;
}
esp_err_t esp_wifi_disconnect(void) { bits |= BIT1; return ESP_OK; }
esp_err_t esp_wifi_connect(void) { assert(running); bits |= BIT0; return ESP_OK; }
esp_err_t esp_wifi_sta_get_ap_info(wifi_ap_record_t *ap)
{
    strcpy((char *)ap->ssid, config.ssid);
    return ESP_OK;
}
esp_err_t esp_netif_get_ip_info(esp_netif_t *sta, esp_netif_ip_info_t *info)
{
    info->ip.addr = 1;
    return ESP_OK;
}
esp_err_t esp_wifi_ap_get_sta_list(wifi_sta_list_t *s) { s->num = 1; return ESP_OK; }
esp_err_t xh_wifi_scan(network_ap_t *aps, uint16_t *count, bool active) { return ESP_OK; }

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
static char pending_name[XH_DEVICE_NAME_MAX + 1], saved_name[XH_DEVICE_NAME_MAX + 1];
static enum { NAME_OK, FAIL_SET, FAIL_COMMIT, FAIL_READ, WRONG_NAME } name_fault;

static bool is(const char *s) { return !strcmp(scenario, s); }
static bool ap_on(void) { return running && mode == WIFI_MODE_APSTA; }
static void open_window(void) { network_button_release(now / 1000 - 3500, 3500); }
static void done(void) { longjmp(complete, 1); }

static char http_name[XH_INSTANCE_NAME_MAX + 1];
static unsigned rename_count;

esp_err_t test_mdns_start(const char *instance)
{
    strcpy(http_name, instance);
    return ESP_OK;
}

esp_err_t mdns_service_instance_name_set(const char *service, const char *proto, const char *instance)
{
    assert(!strcmp(service, "_http") && !strcmp(proto, "_tcp"));
    if (++rename_count == 1) return ESP_FAIL;
    strcpy(http_name, instance);
    return ESP_OK;
}

static void expect_name(const char *name)
{
    network_status_t view;
    network_status(&view);
    assert(!strcmp(view.device_name, name));
    assert(!strcmp(xh_device_id(), "0011a233e4f5"));
    assert(!strcmp(xh_local_address(), "xuanhui-hub-e4f5.local"));
    char instance[XH_INSTANCE_NAME_MAX + 1], ble_name[XH_BLE_NAME_MAX + 1];
    xh_instance_name(instance);
    xh_ble_name(ble_name);
    assert(!strncmp(instance, name, strlen(name)) && !strcmp(instance + strlen(name), " E4F5"));
    if (strlen(instance) <= XH_BLE_NAME_MAX) assert(!strcmp(instance, ble_name));
    else assert(!strcmp(ble_name, "灯灯灯灯灯灯灯灯 E4F5"));
}

static void test_device_name(unsigned n)
{
    assert(!n && !writes);
    expect_name(is("invalid-name") ? "XuanHui" : "书房灯");
    assert(!strcmp(http_name, is("invalid-name") ? "XuanHui E4F5" : "书房灯 E4F5"));
    const char *invalid[] = {
        NULL, "", " ", "　 \xc2\xa0", "\xe2\x80\x8b", "A\nB", "A\x7f", "A\xc2\x80", "A\xe2\x80\xa8",
        "A\x80", "A\xc0\x80", "A\xe0\x80\x80", "A\xed\xa0\x80", "A\xf0\x80\x80\x80",
        "A\xf4\x90\x80\x80", "A\xf5\x80\x80\x80", "A\xe4", "A\xe4\xb8", "A\xf0\x9f\x92",
        "灯灯灯灯灯灯灯灯灯灯灯灯灯灯灯灯1",
    };
    for (size_t i = 0; i < sizeof(invalid)/sizeof(invalid[0]); ++i)
        assert(network_set_device_name(invalid[i]) == ESP_ERR_INVALID_ARG);
    assert(!writes);
    const char *max = "灯灯灯灯灯灯灯灯灯灯灯灯灯灯灯灯";
    assert(strlen(max) == XH_DEVICE_NAME_MAX);
    assert(network_set_device_name(max) == ESP_OK && !strcmp(saved_name, max));
    expect_name(max);
    for (name_fault = FAIL_SET; name_fault <= WRONG_NAME; ++name_fault) {
        assert(network_set_device_name("客厅") == ESP_FAIL);
        expect_name(max);
    }
    name_fault = NAME_OK;
    assert(network_set_device_name("💡 Café") == ESP_OK && !strcmp(saved_name, "💡 Café"));
    expect_name("💡 Café");
    unsigned before = writes;
    assert(xh_claim(XH_SWITCHING));
    assert(network_set_device_name("A") == ESP_ERR_INVALID_STATE);
    xh_finish_switch();
    assert(network_claim_ota());
    assert(network_set_device_name("B") == ESP_ERR_INVALID_STATE);
    xh_ota_failed();
    assert(xh_claim(XH_RESETTING));
    assert(network_set_device_name("C") == ESP_ERR_INVALID_STATE);
    assert(writes == before);
    expect_name("💡 Café");
    done();
}

static void test_rename(unsigned n)
{
    // The 4-byte emoji at byte 22 does not fit the BLE prefix.
    const char *name = "灯灯灯灯灯灯灯💡A";
    char adv[XH_BLE_NAME_MAX + 1];
    switch (n) {
    case 0:
        assert(network_set_device_name(name) == ESP_OK);
        xh_ble_name(adv);
        assert(!strcmp(adv, "灯灯灯灯灯灯灯 E4F5"));
        break;
    case 1:
        assert(rename_count == 1 && !strcmp(http_name, "玄晖 E4F5"));
        break;
    case 2:
        assert(rename_count == 2 && !strcmp(http_name, "灯灯灯灯灯灯灯💡A E4F5"));
        assert(network_set_device_name(name) == ESP_OK);
        break;
    case 3:
        assert(rename_count == 2);
        assert(network_set_device_name("A") == ESP_OK);
        assert(network_set_device_name("卧室") == ESP_OK);
        break;
    case 4:
        assert(rename_count == 3 && !strcmp(http_name, "卧室 E4F5"));
        expect_name("卧室");
        assert(network_pair_state() == XH_PAIR_IDLE && !clear_count && running);
        done();
    default: assert(0);
    }
}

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
        assert(!network_pair_start_ble() && !network_ble_removal_begin());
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

static void test_remote_pair(unsigned n)
{
    static int64_t deadline;
    static uint32_t ticket;
    network_status_t view;
    network_status(&view);
    assert(running && !ap_on() && !network_pair_ap() && !network_setup_allowed());
    assert(network_lan_enabled() && !clear_count);
    switch (n) {
    case 0:
        assert(!network_ble_enabled() && !view.ip[0]);
        assert(network_developer_request(true) && network_developer_pending());
        ble.available = false;
        assert(!network_pair_start_ble());
        ble.available = true;
        ble.busy = true;
        assert(!network_pair_start_ble());
        ble.busy = false;
        ble.incomplete_bonds = true;
        assert(!network_pair_start_ble());
        ble.incomplete_bonds = false;
        ble.bonds = CONFIG_BT_NIMBLE_MAX_BONDS;
        assert(!network_pair_start_ble() && network_developer_pending());
        --ble.bonds;
        assert(network_pair_start_ble() && !network_developer_pending());
        deadline = now + 180000000;
        assert(network_ble_enabled() && network_pair_deadline() == deadline);
        assert(!network_ble_removal_begin() && !network_developer_request(true));
        assert(!network_set_ble(false) && !network_submit(&config, true) && !network_claim_ota());
        break;
    case 1:
        assert(view.ip[0]); // STA can still reconnect during a BLE-only window.
        open_window(); // SW1 cannot turn the remote window into a maintenance AP.
        assert(!network_pair_start_ble() && network_pair_deadline() == deadline);
        ++ble.bonds;
        assert(!network_pair_clear_bonds());
        --ble.bonds;
        ticket = network_pair_request();
        assert(ticket && network_pair_state() == XH_PAIR_PENDING);
        assert(!network_pair_start_ble() && !network_pair_request());
        break;
    case 2:
        assert(!writes && network_pair_result(ticket) == 0);
        network_pair_decide(false);
        assert(network_pair_result(ticket) < 0 && !network_ble_enabled());
        assert(network_pair_start_ble());
        ticket = network_pair_request();
        network_pair_decide(true);
        assert(ticket && network_pair_granted() && network_pair_result(ticket) == 1);
        assert(!network_pair_start_ble() && !network_ble_removal_begin() && !network_claim_ota());
        network_pair_finish(ticket, true);
        assert(!network_pair_granted() && network_ble_enabled() && !writes);
        break;
    case 3:
        assert(!flags && writes == 1 && network_ble_enabled() && !xh_developer_enabled());
        done();
    default: assert(0);
    }
}

static void test_remote_offline(unsigned n)
{
    assert(!running && !ap_on() && !network_lan_enabled() && !network_pair_ap() && !writes);
    switch (n) {
    case 0:
        assert(!network_ble_removal_begin() && network_pair_start_ble());
        assert(!network_submit(&config, true) && !network_set_lan(true));
        break;
    case 1:
        assert(network_pair_state() == XH_PAIR_OPEN);
        network_button_release(now / 1000 - 80, 80);
        assert(network_pair_state() == XH_PAIR_IDLE && network_pair_start_ble());
        now += 180000000;
        assert(!network_pair_request() && !network_pair_deadline());
        break;
    case 2:
        assert(network_pair_state() == XH_PAIR_IDLE && flags == 1);
        done();
    default: assert(0);
    }
}

static void test_remote_conflicts(unsigned n)
{
    network_ap_t aps[XH_SCAN_LIMIT];
    uint16_t count;
    switch (n) {
    case 0:
        assert(network_scan(aps, &count, false) == ESP_OK);
        assert(network_claim_ota() && !network_pair_start_ble() && !network_ble_removal_begin());
        xh_ota_failed();
        assert(xh_claim(XH_SWITCHING) && !network_pair_start_ble() && !network_ble_removal_begin());
        xh_finish_switch();
        ble.bonds = ble.authenticated = 1;
        ble.busy = true;
        assert(!network_set_lan(false));
        ble.busy = false;
        assert(network_ble_removal_begin() && !network_ble_removal_begin());
        assert(!network_pair_start_ble() && !network_set_lan(false) && !network_set_ble(false));
        assert(!network_claim_ota() && !network_submit(&config, true));
        open_window();
        assert(network_pair_state() == XH_PAIR_IDLE);
        break;
    case 1:
        assert(!clear_count && !network_pair_start_ble());
        network_ble_removal_end();
        open_window();
        assert(network_pair_state() == XH_PAIR_OPEN && !network_pair_start_ble());
        break;
    case 2:
        assert(ap_on() && network_pair_ap());
        network_pair_cancel();
        assert(!network_pair_start_ble()); // Physical AP shutdown still pending.
        break;
    case 3:
        assert(!ap_on() && network_pair_start_ble());
        network_pair_cancel();
        assert(xh_claim(XH_RESETTING) && !network_pair_start_ble() && !network_ble_removal_begin());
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
    if (is("rename")) { step = test_rename; have_admin = true; }
    if (is("radio")) { step = test_radio; fail_starts = 1; }
    if (is("pairing")) step = test_pairing;
    if (is("remote-pair")) { step = test_remote_pair; have_admin = true; flags = 2; }
    if (is("remote-offline")) { step = test_remote_offline; have_admin = true; flags = 1; }
    if (is("remote-conflicts")) { step = test_remote_conflicts; have_admin = true; }
    if (is("first-wifi")) step = test_first_wifi;
    if (is("clear")) { step = test_clear; have_admin = true; }
    if (is("restore")) { step = test_restore; have_admin = true; flags = 1; }
    if (is("reset")) step = test_reset;
    if (is("device-name") || is("invalid-name")) {
        have_admin = true;
        step = test_device_name;
        xh_set_language(true);
        strcpy(saved_name, is("device-name") ? "书房灯" : "bad\xff");
    }
    esp_err_t err = network_start();
    if (!step) {
        assert(err != ESP_OK && !worker && !running && !writes && !network_setup_allowed());
    } else {
        assert(err == ESP_OK && worker);
        if (!saved_name[0]) {
            network_status_t view;
            network_status(&view);
            assert(!strcmp(view.device_name, "玄晖"));
        }
        if (!setjmp(complete)) worker(NULL);
    }
    printf("network %s passed\n", scenario);
}

void xh_ble_status(xh_ble_status_t *out) { *out = ble; }
void xh_ble_drain(void) { assert(xh_operation() == XH_UPDATING); }
bool xh_ble_store_empty(void) { return verified_empty; }
void xh_ble_retry(void) { ++retry_count; }
esp_err_t xh_ble_clear_local(void)
{
    ++clear_count;
    assert(xh_operation() == XH_NORMAL && !network_pair_clear_bonds());
    assert(!network_pair_start_ble() && !network_ble_removal_begin());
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
esp_err_t nvs_commit(nvs_handle_t h)
{
    if (name_fault == FAIL_COMMIT) return ESP_FAIL;
    if (pending_name[0]) strcpy(saved_name, pending_name);
    return ESP_OK;
}
esp_err_t nvs_set_str(nvs_handle_t h, const char *key, const char *v)
{
    assert(h == 7 && !strcmp(key, "xh_device_name") && strlen(v) < sizeof(pending_name));
    ++writes;
    if (name_fault == FAIL_SET) return ESP_FAIL;
    strcpy(pending_name, v);
    return ESP_OK;
}
esp_err_t nvs_get_str(nvs_handle_t h, const char *key, char *v, size_t *n)
{
    assert(h == 7 && !strcmp(key, "xh_device_name") && *n == sizeof(saved_name));
    if (name_fault == FAIL_READ) return ESP_FAIL;
    if (!saved_name[0]) return ESP_ERR_NVS_NOT_FOUND;
    strcpy(v, name_fault == WRONG_NAME ? "other" : saved_name);
    *n = strlen(v) + 1;
    return ESP_OK;
}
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
void hex_encode(const uint8_t *data, size_t n, char *out)
{
    for (size_t i = 0; i < n; ++i) snprintf(out + 2*i, 3, "%02x", data[i]);
}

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
esp_err_t xh_wifi_scan(network_ap_t *aps, uint16_t *count, bool active)
{
    assert(!network_pair_start_ble()); // The radio gate belongs to the scan.
    return ESP_OK;
}

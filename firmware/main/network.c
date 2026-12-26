#include "identity.h"
#include <stdio.h>
#include <string.h>
#include "xuanhui-hub.h"
#include "scan-diag.h"
#include "settings-store.h"
#include "esp_check.h"
#include "esp_event.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_netif.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/event_groups.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "mdns.h"
#include "nvs.h"
#ifdef XH_BLE_CONTROL
#include "ble-control.h"
#include "display-name.h"
#include "pair-mode.h"
#include <stdatomic.h>
#endif

// NimBLE must never wait on the network mutex (held during flash writes).
// Publish a complete name in one short critical section. The suffix is
// initialized from the station MAC before any services are started.
static portMUX_TYPE name_lock = portMUX_INITIALIZER_UNLOCKED;
static char suffix[sizeof(" FFFF")];
static char instance[XH_INSTANCE_NAME_MAX + 1];

static void set_instance_name(const char *base)
{
    char name[sizeof(instance)] = {0};
    snprintf(name, sizeof(name), "%s%s", base, suffix);
    portENTER_CRITICAL(&name_lock);
    memcpy(instance, name, sizeof(instance));
    portEXIT_CRITICAL(&name_lock);
}

void xh_instance_name(char out[XH_INSTANCE_NAME_MAX + 1])
{
    portENTER_CRITICAL(&name_lock);
    memcpy(out, instance, sizeof(instance));
    portEXIT_CRITICAL(&name_lock);
}

void xh_ble_name(char out[XH_BLE_NAME_MAX + 1])
{
    char name[sizeof(instance)];
    xh_instance_name(name);
    size_t n = strlen(name);
    if (n <= XH_BLE_NAME_MAX) {
        memcpy(out, name, n + 1);
        return;
    }
    // Reserve space for the complete suffix. Never split a UTF-8 sequence.
    n = XH_BLE_NAME_MAX - (sizeof(suffix) - 1);
    while (((uint8_t)name[n] & 0xc0) == 0x80) --n;
    memcpy(out, name, n);
    memcpy(out + n, suffix, sizeof(suffix));
}

static SemaphoreHandle_t lock;
static QueueHandle_t requests;
static EventGroupHandle_t events;
static esp_netif_t *sta;
static nvs_handle_t storage;
static xh_config_t saved;
static network_status_t status;
static maintenance_ap_t maintenance;
static bool radio_busy;
#ifdef XH_BLE_CONTROL
static atomic_bool http_name_changed;
static atomic_bool ap_active;
// Owned by network_start, then exclusively by the Wi-Fi worker. Changing
// mode/configuration does not restart a stopped ESP-IDF radio.
static bool stopped = true;
static atomic_bool setup_preloaded;
enum { BONDS_IDLE, BONDS_CLEAR_LOCAL, BONDS_REMOVE };
static atomic_int bond_update;
// The station and BLE policy survives a reboot independently of Wi-Fi credentials.
enum { NO_LAN = 1, NO_BLE = 2, ALLOW_BIN = 4 };
static atomic_uint policy;
static atomic_bool admin_set;
static portMUX_TYPE button_lock = portMUX_INITIALIZER_UNLOCKED;
static int64_t developer_since;
static bool confirmed, enable_ble;
static xh_pair_mode_t pairing;

static xh_pair_mode_t pair_snapshot(void)
{
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, esp_timer_get_time());
    xh_pair_mode_t view = pairing;
    portEXIT_CRITICAL(&button_lock);
    return view;
}

xh_pair_state_t network_pair_state(void) { return pair_snapshot().state; }
bool network_pair_granted(void) { return pair_snapshot().granted; }

static void cancel_developer_request(void)
{
    developer_since = 0;
    confirmed = false;
}

bool network_pair_start_ble(void)
{
    xh_ble_status_t ble;
    xSemaphoreTake(lock, portMAX_DELAY);
    xh_ble_status(&ble);
    portENTER_CRITICAL(&button_lock);
    int64_t now = esp_timer_get_time();
    pair_expire(&pairing, now);
    // Never reuse a physical window or an AP that is still shutting down.
    bool ok = ble.available && !ble.busy && !ble.incomplete_bonds &&
              ble.bonds < CONFIG_BT_NIMBLE_MAX_BONDS && network_admin_set() &&
              !radio_busy && !ap_active && !bond_update && xh_operation() == XH_NORMAL &&
              pair_open(&pairing, now, false);
    if (ok) cancel_developer_request();
    portEXIT_CRITICAL(&button_lock);
    xSemaphoreGive(lock);
    return ok;
}

bool network_ble_removal_begin(void)
{
    // Reserve the operation without holding a lock across NimBLE callbacks.
    xSemaphoreTake(lock, portMAX_DELAY);
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, esp_timer_get_time());
    bool ok = network_admin_set() && network_lan_enabled() && !pairing.deadline_us &&
              !bond_update && xh_operation() == XH_NORMAL;
    if (ok) bond_update = BONDS_REMOVE;
    portEXIT_CRITICAL(&button_lock);
    xSemaphoreGive(lock);
    return ok;
}

void network_ble_removal_end(void)
{
    bond_update = BONDS_IDLE;
}

bool network_pair_clear_bonds(void)
{
    // Called from the power loop. Never wait there for Wi-Fi or the host.
    xh_ble_status_t ble;
    xh_ble_status(&ble);
    if (!ble.available || ble.busy || (ble.bonds < CONFIG_BT_NIMBLE_MAX_BONDS && !ble.incomplete_bonds))
        return false;
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, esp_timer_get_time());
    bool ok = xh_operation() == XH_NORMAL && pairing.state == XH_PAIR_OPEN &&
              pairing.with_ap && !bond_update;
    if (ok) {
        bond_update = BONDS_CLEAR_LOCAL;
        pair_end(&pairing);
    }
    portEXIT_CRITICAL(&button_lock);
    return ok;
}

int64_t network_pair_deadline(void)
{
    xh_pair_mode_t view = pair_snapshot();
    return view.granted ? 0 : view.deadline_us;
}

bool network_pair_ap(void)
{
    return atomic_load(&ap_active) && pair_snapshot().with_ap;
}

void network_pair_cancel(void)
{
    portENTER_CRITICAL(&button_lock);
    pair_end(&pairing);
    portEXIT_CRITICAL(&button_lock);
}

uint32_t network_pair_request(void)
{
    portENTER_CRITICAL(&button_lock);
    uint32_t id = xh_operation() == XH_NORMAL ? pair_reserve(&pairing, esp_timer_get_time()) : 0;
    portEXIT_CRITICAL(&button_lock);
    return id;
}

int network_pair_result(uint32_t id)
{
    portENTER_CRITICAL(&button_lock);
    int result = pair_result(&pairing, esp_timer_get_time(), id);
    portEXIT_CRITICAL(&button_lock);
    return result;
}

void network_pair_decide(bool accept)
{
    portENTER_CRITICAL(&button_lock);
    pair_answer(&pairing, esp_timer_get_time(), accept);
    portEXIT_CRITICAL(&button_lock);
}

void network_pair_finish(uint32_t id, bool success)
{
    portENTER_CRITICAL(&button_lock);
    int decision = pair_result(&pairing, esp_timer_get_time(), id);
    if (decision >= 0) {
        if (success && decision == 1) enable_ble = true;
        pair_end(&pairing);
    }
    portEXIT_CRITICAL(&button_lock);
}

bool network_admin_set(void) { return atomic_load(&admin_set); }
bool network_lan_enabled(void) { return !(atomic_load(&policy) & NO_LAN); }
bool network_ble_enabled(void)
{
    if (!(atomic_load(&policy) & NO_BLE)) return true;
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, esp_timer_get_time());
    bool enabled = enable_ble || pairing.deadline_us;
    portEXIT_CRITICAL(&button_lock);
    return enabled;
}
bool xh_developer_enabled(void) { return (atomic_load(&policy) & ALLOW_BIN) != 0; }

static bool store_flag(unsigned bit, bool set)
{
    if (xh_operation() != XH_NORMAL) return false;
    unsigned old = atomic_load(&policy);
    unsigned next = set ? old | bit : old & ~bit;
    if (next == old) return true;
    if ((next & (NO_BLE | NO_LAN)) == (NO_BLE | NO_LAN) ||
        nvs_set_u8(storage, "xh_access", next) != ESP_OK || nvs_commit(storage) != ESP_OK) return false;
    atomic_store(&policy, next);
    return true;
}

bool network_set_lan(bool enabled)
{
    xh_ble_status_t ble;
    xSemaphoreTake(lock, portMAX_DELAY);
    xh_ble_status(&ble);
    bool ok = !radio_busy && !pair_snapshot().deadline_us && !bond_update &&
              (enabled || (ble.available && !ble.busy && ble.bonds &&
                           ble.authenticated && network_ble_enabled())) &&
              store_flag(NO_LAN, !enabled);
    xSemaphoreGive(lock);
    return ok;
}

bool network_set_ble(bool enabled)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool ok = !pair_snapshot().deadline_us && !bond_update &&
              (enabled || (network_lan_enabled() && status.configured)) && store_flag(NO_BLE, !enabled);
    xSemaphoreGive(lock);
    return ok;
}

bool network_set_admin(const admin_key_t *admin)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, esp_timer_get_time());
    bool ok = !network_admin_set() && !radio_busy && !pairing.deadline_us &&
              !bond_update && xh_claim(XH_SWITCHING);
    portEXIT_CRITICAL(&button_lock);
    if (ok) {
        xh_config_t initial = {.admin = *admin};
        ok = settings_network_commit(storage, &initial, sizeof(initial)) == ESP_OK;
        if (ok) {
            saved = initial;
            atomic_store(&admin_set, true);
        }
        xh_finish_switch();
    }
    xSemaphoreGive(lock);
    return ok;
}

static bool read_device_name(char *out)
{
    size_t n = XH_DEVICE_NAME_MAX + 1;
    return nvs_get_str(storage, XH_NVS_DEVICE_NAME, out, &n) == ESP_OK &&
           n && n <= XH_DEVICE_NAME_MAX + 1 && out[n - 1] == 0 &&
           strlen(out) == n - 1 && valid_device_name(out);
}

esp_err_t network_set_device_name(const char *name)
{
    if (!valid_device_name(name)) return ESP_ERR_INVALID_ARG;
    // This lock also serializes OTA admission, Wi-Fi changes and network_forget().
    xSemaphoreTake(lock, portMAX_DELAY);
    esp_err_t err = ESP_ERR_INVALID_STATE;
    if (xh_operation() == XH_NORMAL) {
        char saved_name[sizeof(status.device_name)];
        err = ESP_FAIL;
        if (nvs_set_str(storage, XH_NVS_DEVICE_NAME, name) == ESP_OK &&
            nvs_commit(storage) == ESP_OK && read_device_name(saved_name) && !strcmp(saved_name, name)) {
            if (strcmp(status.device_name, saved_name)) {
                strcpy(status.device_name, saved_name);
                set_instance_name(saved_name);
                http_name_changed = true;
            }
            err = ESP_OK;
        }
    }
    xSemaphoreGive(lock);
    return err;
}

static bool pending_at(int64_t ms)
{
    return developer_since > 0 && ms >= developer_since && ms - developer_since < 60000;
}

bool network_developer_pending(void)
{
    portENTER_CRITICAL(&button_lock);
    bool pending = confirmed || pending_at(esp_timer_get_time() / 1000);
    portEXIT_CRITICAL(&button_lock);
    return pending;
}

bool network_developer_request(bool enabled)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool ok = xh_operation() == XH_NORMAL;
    if (ok) {
        portENTER_CRITICAL(&button_lock);
        pair_expire(&pairing, esp_timer_get_time());
        if (enabled && (pairing.deadline_us || bond_update)) ok = false;
        developer_since = ok && enabled && !xh_developer_enabled() ? esp_timer_get_time() / 1000 : 0;
        confirmed = false;
        portEXIT_CRITICAL(&button_lock);
        if (!enabled) ok = store_flag(ALLOW_BIN, false);
    }
    xSemaphoreGive(lock);
    return ok;
}

void network_button_release(int64_t pressed_ms, unsigned held_ms)
{
    // Judge the actual release, excluding the release debounce period.
    int64_t ms = pressed_ms + held_ms;
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, ms * 1000);
    if (held_ms >= 30 && held_ms < 1000) {
        if (pairing.deadline_us) pair_end(&pairing);
        else if (pending_at(ms) && pressed_ms > developer_since) confirmed = true;
    } else if (xh_operation() == XH_NORMAL && !bond_update && pair_begin(&pairing, pressed_ms, held_ms)) {
        cancel_developer_request();
    }
    portEXIT_CRITICAL(&button_lock);
}

static void commit_confirmation(void)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    portENTER_CRITICAL(&button_lock);
    // A valid press can precede the end of a Wi-Fi operation. Only the
    // release must fall inside the window. Explicit cancellation clears it.
    bool idle = xh_operation() == XH_NORMAL;
    bool grant = confirmed && idle;
    bool restore = enable_ble && idle;
    if (grant) cancel_developer_request();
    portEXIT_CRITICAL(&button_lock);
    if (restore && store_flag(NO_BLE, false)) {
        portENTER_CRITICAL(&button_lock);
        enable_ble = false;
        portEXIT_CRITICAL(&button_lock);
    }
    if (grant && !store_flag(ALLOW_BIN, true)) ESP_LOGW("xh_network", "Developer mode not saved");
    xSemaphoreGive(lock);
}

static bool unclaimed(void)
{
    xh_ble_status_t ble;
    xh_ble_status(&ble);
    // With no running host a new device can still use its physical
    // setup window, but only if the preflight verified both stores empty.
    return !network_admin_set() && !ble.bonds && !ble.incomplete_bonds &&
           (ble.available || xh_ble_store_empty());
}

bool network_setup_allowed(void)
{
    xh_pair_mode_t view = pair_snapshot();
    return ap_active && setup_preloaded && view.with_ap && view.state == XH_PAIR_OPEN && unclaimed();
}
#else
static bool ap_active;
#endif
#ifdef XH_SCAN_USB
static char usb_setup_ssid[XH_SETUP_SSID_SIZE]; // Set once before Wi-Fi starts.

static bool usb_setup_locked(void)
{
    return usb_setup_ssid[0] && !status.configured && !status.connecting &&
           xh_operation() == XH_NORMAL;
}

bool network_usb_setup(char ssid[XH_SETUP_SSID_SIZE])
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool setup = usb_setup_locked();
    if (setup && ssid) memcpy(ssid, usb_setup_ssid, sizeof(usb_setup_ssid));
    xSemaphoreGive(lock);
    return setup;
}
#endif
static const EventBits_t GOT_IP = BIT0, DISCONNECTED = BIT1;
#ifndef XH_BLE_CONTROL
static const int64_t MAINTENANCE_DELAY_US = 15000000;
#endif
static char hostname[sizeof(XH_HOSTNAME "-ffff")] = XH_HOSTNAME;
static char device_id[13];
static const char *accessory_name = XH_NAME;
static char local_address[sizeof(XH_HOSTNAME "-ffff.local")];

void xh_set_language(bool english) { accessory_name = english ? XH_NAME_EN : XH_NAME; }
const char *xh_device_id(void) { return device_id; }
const char *xh_name(void) { return accessory_name; }
const char *xh_local_address(void) { return local_address; }

static void wifi_event(void *arg, esp_event_base_t base, int32_t id, void *data)
{
#if defined(XH_SCAN_AB) || defined(XH_SCAN_USB)
    if (base == WIFI_EVENT && id == WIFI_EVENT_AP_STACONNECTED) {
        const wifi_event_ap_staconnected_t *station = data;
        ESP_LOGI("xh_scan_diag", "ap-join aid=%u", (unsigned)station->aid);
        return;
    }
    if (base == WIFI_EVENT && id == WIFI_EVENT_AP_STADISCONNECTED) {
        const wifi_event_ap_stadisconnected_t *station = data;
        ESP_LOGI("xh_scan_diag", "ap-leave aid=%u reason=%u", (unsigned)station->aid, (unsigned)station->reason);
        return;
    }
#endif
    if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        const ip_event_got_ip_t *ip = data;
        xSemaphoreTake(lock, portMAX_DELAY);
        // A DHCP renewal may change the IP without a fresh association.
        // Only the worker may publish the address of a candidate network.
        if (status.ip[0] && !status.connecting)
            snprintf(status.ip, sizeof(status.ip), IPSTR, IP2STR(&ip->ip_info.ip));
        xEventGroupSetBits(events, GOT_IP);
        xSemaphoreGive(lock);
    } else if ((base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) ||
               (base == IP_EVENT && id == IP_EVENT_STA_LOST_IP)) {
        xSemaphoreTake(lock, portMAX_DELAY);
        if (base == WIFI_EVENT || status.ip[0]) {
            status.ip[0] = 0;
            xEventGroupSetBits(events, DISCONNECTED);
        }
        xSemaphoreGive(lock);
    }
}

static void close_ap(void);

static bool connect_station(const xh_config_t *config, esp_netif_ip_info_t *info)
{
    wifi_config_t settings = {0};
    memcpy(settings.sta.ssid, config->ssid, strlen(config->ssid));
    memcpy(settings.sta.password, config->password, strlen(config->password));
    settings.sta.threshold.authmode = config->password[0] ? WIFI_AUTH_WPA_PSK : WIFI_AUTH_OPEN;
    settings.sta.failure_retry_cnt = 1;
    // Consume the old station's disconnect before waiting for the new attempt.
    xEventGroupClearBits(events, GOT_IP | DISCONNECTED);
    if (esp_wifi_disconnect() == ESP_OK)
        xEventGroupWaitBits(events, DISCONNECTED, pdTRUE, pdFALSE, pdMS_TO_TICKS(500));
    xEventGroupClearBits(events, GOT_IP | DISCONNECTED);
    if (esp_wifi_set_config(WIFI_IF_STA, &settings) != ESP_OK || esp_wifi_connect() != ESP_OK)
        return false;
    int64_t end = esp_timer_get_time() + 20000000;
    EventBits_t result;
    do {
#ifdef XH_BLE_CONTROL
        bool want_ap = pair_snapshot().with_ap;
        if (ap_active && !want_ap) close_ap();
        if (stopped || bond_update == BONDS_CLEAR_LOCAL || xh_operation() == XH_RESETTING ||
            (!ap_active && want_ap && xh_operation() == XH_NORMAL)) return false;
#endif
        result = xEventGroupWaitBits(events, GOT_IP | DISCONNECTED, pdTRUE, pdFALSE, pdMS_TO_TICKS(100));
    } while (!result && esp_timer_get_time() < end);
    wifi_ap_record_t current;
    return (result & GOT_IP) && !(result & DISCONNECTED) &&
           esp_wifi_sta_get_ap_info(&current) == ESP_OK &&
           !strcmp((char *)current.ssid, config->ssid) &&
           esp_netif_get_ip_info(sta, info) == ESP_OK && info->ip.addr;
}

static bool begin_radio(xh_operation_t expected, bool setup_only)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool allowed = !radio_busy && xh_operation() == expected;
#ifdef XH_SCAN_USB
    // Recheck at scan admission, not just when USB submits the loopback GET.
    if (setup_only) allowed = allowed && usb_setup_locked();
#else
    (void)setup_only;
#endif
    if (allowed) radio_busy = true;
    xSemaphoreGive(lock);
    return allowed;
}

static void finish_radio(bool requested)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    radio_busy = false;
    if (requested) xh_finish_switch();
    xSemaphoreGive(lock);
}

static bool maintenance_has_clients(void)
{
    wifi_sta_list_t stations = {0};
    return esp_wifi_ap_get_sta_list(&stations) != ESP_OK || stations.num != 0;
}

#ifdef XH_BLE_CONTROL
// Preload WPA2 while the radio is stopped. Adding the AP to an existing
// station then leaves the LAN and its clients connected.
static bool program_ap(bool setup)
{
    wifi_config_t ap = {.ap = {.authmode = WIFI_AUTH_WPA2_PSK, .max_connection = 4}};
    if (setup) {
        ap.ap.authmode = WIFI_AUTH_OPEN;
        snprintf((char *)ap.ap.ssid, sizeof(ap.ap.ssid), "XuanHui-%.4s",
                 maintenance.ssid + strlen("XuanHui-Recovery-"));
    } else {
        strlcpy((char *)ap.ap.ssid, maintenance.ssid, sizeof(ap.ap.ssid));
        strlcpy((char *)ap.ap.password, maintenance.password, sizeof(ap.ap.password));
    }
    return esp_wifi_set_config(WIFI_IF_AP, &ap) == ESP_OK;
}

static bool start_radio(void)
{
    if (stopped && esp_wifi_start() != ESP_OK) return false;
    stopped = false;
    return true;
}

static bool stop_radio(void)
{
    if (!stopped && esp_wifi_stop() != ESP_OK) return false;
    stopped = true;
    ap_active = false;
    xSemaphoreTake(lock, portMAX_DELAY);
    status.ip[0] = 0;
    status.recovery_ap = false;
    xSemaphoreGive(lock);
    return true;
}

static bool open_pair_ap(void)
{
    if (!pair_snapshot().with_ap) return false;
    bool setup = unclaimed();
    bool reprogram = setup_preloaded != setup;
    if (reprogram && !stop_radio()) return false;
    if (!pair_snapshot().with_ap || esp_wifi_set_mode(WIFI_MODE_APSTA) != ESP_OK) return false;
    if (reprogram) {
        if (!program_ap(setup)) return false;
        setup_preloaded = setup;
    }
    // Retry from the actual stop/start state. If the window ends while
    // stopped the next worker iteration restores STA, when enabled.
    if (stopped && (!pair_snapshot().with_ap || !start_radio())) return false;
    ap_active = true;
    if (!pair_snapshot().with_ap || setup != unclaimed()) {
        close_ap();
        return false;
    }
    xSemaphoreTake(lock, portMAX_DELAY);
    status.recovery_ap = !setup;
    xSemaphoreGive(lock);
    ESP_LOGI("xh_network", "Pairing AP started (%s)", setup ? "setup" : "WPA2");
    return true;
}
#else
static void open_maintenance(void)
{
    wifi_config_t ap = {.ap = {.authmode = WIFI_AUTH_WPA2_PSK, .max_connection = 4}};
    strlcpy((char *)ap.ap.ssid, maintenance.ssid, sizeof(ap.ap.ssid));
    strlcpy((char *)ap.ap.password, maintenance.password, sizeof(ap.ap.password));
    // Program WPA2 before starting the AP so it never advertises an open network.
    esp_err_t err = esp_wifi_stop();
    if (err == ESP_OK) err = esp_wifi_set_mode(WIFI_MODE_APSTA);
    if (err == ESP_OK) err = esp_wifi_set_config(WIFI_IF_AP, &ap);
    if (err == ESP_OK) err = esp_wifi_start();
    if (err != ESP_OK) {
        ESP_LOGE("xh_network", "Could not open maintenance Wi-Fi: %s", esp_err_to_name(err));
        if (esp_wifi_set_mode(WIFI_MODE_STA) == ESP_OK) esp_wifi_start();
        return;
    }
    ap_active = true;
    xSemaphoreTake(lock, portMAX_DELAY);
    status.recovery_ap = true;
    xSemaphoreGive(lock);
    ESP_LOGI("xh_network", "Maintenance Wi-Fi: %s, http://192.168.4.1", maintenance.ssid);
}

#endif

static void close_ap(void)
{
    if (esp_wifi_set_mode(WIFI_MODE_STA) != ESP_OK) {
#ifdef XH_BLE_CONTROL
        // Fail closed. If even stop fails, keep ap_active true so shutdown
        // is retried and an update cannot seize the radio in the meantime.
        stop_radio();
#endif
        return;
    }
    ap_active = false;
#ifdef XH_BLE_CONTROL
    ESP_LOGI("xh_network", "Pairing AP stopped");
#endif
    xSemaphoreTake(lock, portMAX_DELAY);
    status.recovery_ap = false;
    xSemaphoreGive(lock);
}

static void network_worker(void *arg)
{
    int64_t next_retry = 0;
#ifndef XH_BLE_CONTROL
    int64_t offline_since = 0;
#endif
    xh_config_t candidate;
    while (true) {
        bool requested = xQueueReceive(requests, &candidate, pdMS_TO_TICKS(150)) == pdTRUE;
        network_status_t view;
        network_status(&view);
#ifdef XH_BLE_CONTROL
        // Reset can remain latched if flash erasure fails. Shut down even
        // then, without waiting for ownership to return to XH_NORMAL.
        if (xh_operation() == XH_RESETTING) {
            network_pair_cancel();
            if (!stopped && begin_radio(XH_RESETTING, false)) {
                stop_radio();
                finish_radio(false);
            }
            continue;
        }
        // Do not hold the network mutex while mDNS sends its goodbye/probe.
        // A newer rename during this call leaves the flag set for the next tick.
        if (atomic_exchange(&http_name_changed, false)) {
            char name[sizeof(instance)];
            xh_instance_name(name);
            if (mdns_service_instance_name_set("_http", "_tcp", name) != ESP_OK)
                http_name_changed = true;
        }
        commit_confirmation();
        if (!requested && bond_update == BONDS_CLEAR_LOCAL) {
            if (!begin_radio(XH_NORMAL, false)) continue;
            if (ap_active) close_ap();
            esp_err_t err = xh_ble_clear_local();
            if (err != ESP_OK) ESP_LOGW("xh_network", "Local bond clear: %s", esp_err_to_name(err));
            finish_radio(false);
            bond_update = BONDS_IDLE;
            continue;
        }
        bool want_ap = pair_snapshot().with_ap;
        if (want_ap) xh_ble_retry();
        if (!requested && (want_ap != ap_active || (ap_active && setup_preloaded != unclaimed())) &&
            begin_radio(XH_NORMAL, false)) {
            if (ap_active) close_ap();
            else if (open_pair_ap()) next_retry = 0;
            finish_radio(false);
            continue;
        }
        if (!requested && !want_ap && stopped == network_lan_enabled() && begin_radio(XH_NORMAL, false)) {
            if (stopped) {
                if (esp_wifi_set_mode(WIFI_MODE_STA) == ESP_OK && start_radio()) next_retry = 0;
            } else stop_radio();
            finish_radio(false);
            continue;
        }
        if (!requested && (stopped || !network_lan_enabled())) continue;
        int64_t now = esp_timer_get_time();
        if (!requested) {
#else
        int64_t now = esp_timer_get_time();
        if (!view.configured || view.ip[0]) offline_since = 0;
        else if (!offline_since) offline_since = now;
        if (!requested) {
            if (view.configured && ap_active && (view.ip[0] || !view.recovery_ap) &&
                begin_radio(XH_NORMAL, false)) {
                close_ap();
                finish_radio(false);
            }
            if (offline_since && !ap_active && now - offline_since >= MAINTENANCE_DELAY_US &&
                begin_radio(XH_NORMAL, false)) {
                open_maintenance();
                finish_radio(false);
            }
#endif
            if (view.ip[0] || !view.configured || now < next_retry ||
                (ap_active && maintenance_has_clients())) continue;
        }
        if (!begin_radio(requested ? XH_SWITCHING : XH_NORMAL, false)) continue;
        xSemaphoreTake(lock, portMAX_DELAY);
        if (!requested) candidate = saved;
        xSemaphoreGive(lock);
        esp_netif_ip_info_t info = {0};
#ifdef XH_BLE_CONTROL
        // A BLE client can submit credentials immediately after re-enabling
        // LAN, before the worker gets its next periodic wakeup.
        if (stopped && network_lan_enabled() && esp_wifi_set_mode(WIFI_MODE_STA) == ESP_OK)
            start_radio();
        bool connected = !stopped && connect_station(&candidate, &info);
#else
        bool connected = connect_station(&candidate, &info);
#endif
        // Serialize the final admission check, NVS commit and RAM publication
        // with network_forget(). A late connect cannot resurrect credentials.
        xSemaphoreTake(lock, portMAX_DELAY);
        if (xh_operation() == XH_RESETTING) {
            xSemaphoreGive(lock);
            finish_radio(requested);
            continue;
        }
        if (xEventGroupGetBits(events) & DISCONNECTED) connected = false;
        bool committed = connected;
#ifdef XH_BLE_CONTROL
        if (requested && ((!network_admin_set() && !network_setup_allowed()) ||
                          (!network_lan_enabled() && !network_pair_ap()))) committed = false;
#endif
        if (requested && committed) {
            committed = settings_network_commit(storage, &candidate, sizeof(candidate)) == ESP_OK;
        }
        if (requested) {
            if (committed) {
                saved = candidate;
                status.configured = true;
#ifdef XH_BLE_CONTROL
                atomic_store(&admin_set, true);
                network_pair_cancel();
#endif
            } else {
                status.error = connected ? XH_NETWORK_SAVE_FAILED : XH_NETWORK_CONNECT_FAILED;
            }
            status.connecting = false;
        }
        if (committed) {
            snprintf(status.ip, sizeof(status.ip), IPSTR, IP2STR(&info.ip));
            strlcpy(status.ssid, candidate.ssid, sizeof(status.ssid));
        } else status.ip[0] = 0;
        xSemaphoreGive(lock);
        if (committed) ESP_LOGI("xh_network", "LAN address: http://" IPSTR, IP2STR(&info.ip));
#ifdef XH_BLE_CONTROL
        if (committed && requested && ap_active) close_ap();
        if (!committed) esp_wifi_disconnect();
#else
        if (committed && ap_active) {
            // Let the phone's one-second status poll receive the new LAN address.
            vTaskDelay(pdMS_TO_TICKS(2000));
            network_status(&view);
            if ((view.ip[0] || !view.recovery_ap) && xh_operation() != XH_RESETTING) close_ap();
        } else if (!committed) {
            esp_wifi_disconnect();
        }
#endif
        finish_radio(requested);
#ifdef XH_BLE_CONTROL
        if (requested && committed && !network_lan_enabled()) {
            xSemaphoreTake(lock, portMAX_DELAY);
            if (!store_flag(NO_LAN, false)) ESP_LOGE("xh_network", "Could not enable LAN");
            xSemaphoreGive(lock);
        }
#endif
        // Restore the known-good station promptly after a failed change.
        // Subsequent failures still back off while local lighting keeps running.
        next_retry = requested && !committed && view.configured ? 0 : esp_timer_get_time() + 5000000;
    }
}

void network_forget(void)
{
    xSemaphoreTake(lock, portMAX_DELAY);
#ifdef XH_BLE_CONTROL
    network_pair_cancel();
#endif
    xQueueReset(requests);
    memset(&saved, 0, sizeof(saved));
    memset(&status, 0, sizeof(status));
    xSemaphoreGive(lock);
    esp_wifi_disconnect();
}

void network_status(network_status_t *out)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    *out = status;
    xSemaphoreGive(lock);
}

bool network_admin(admin_key_t *out)
{
    xSemaphoreTake(lock, portMAX_DELAY);
#ifdef XH_BLE_CONTROL
    bool exists = network_admin_set() && xh_operation() != XH_RESETTING;
#else
    bool exists = status.configured && xh_operation() != XH_RESETTING;
#endif
    *out = saved.admin;
    xSemaphoreGive(lock);
    return exists;
}

bool network_maintenance_ap(maintenance_ap_t *out)
{
    xSemaphoreTake(lock, portMAX_DELAY);
#ifdef XH_BLE_CONTROL
    bool available = network_admin_set() && xh_operation() != XH_RESETTING;
#else
    bool available = status.configured && xh_operation() != XH_RESETTING;
#endif
    if (available) *out = maintenance;
    xSemaphoreGive(lock);
    return available;
}

esp_err_t network_scan(network_ap_t aps[XH_SCAN_LIMIT], uint16_t *count, bool setup_only)
{
    *count = 0;
    if (!begin_radio(XH_NORMAL, setup_only)) {
        scan_diag_mark("radio-denied", ESP_ERR_INVALID_STATE, 0);
        return ESP_ERR_INVALID_STATE;
    }
    // AP mode is stable under the radio gate. Do not let reconnect or OTA
    // interleave with the per-channel scans or consume their records.
    esp_err_t err = xh_wifi_scan(aps, count, ap_active);
    finish_radio(false);
    return err;
}

bool network_submit(const xh_config_t *candidate, bool was_configured)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool ok = false;
#ifdef XH_BLE_CONTROL
    bool allowed = network_admin_set() == was_configured &&
                   (network_lan_enabled() || network_pair_ap()) &&
                   (was_configured || network_setup_allowed());
    // Serialize with a GATT request. Even a transient SWITCHING state
    // would make the BLE host cancel a pending or approved pairing.
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, esp_timer_get_time());
    bool can_switch = !pairing.deadline_us || (pairing.with_ap && pairing.state == XH_PAIR_OPEN);
    bool claimed = allowed && !radio_busy && !bond_update && can_switch && xh_claim(XH_SWITCHING);
    portEXIT_CRITICAL(&button_lock);
#else
    bool claimed = status.configured == was_configured && !radio_busy && xh_claim(XH_SWITCHING);
#endif
    if (claimed) {
        ok = xQueueSend(requests, candidate, 0) == pdTRUE;
        if (ok) {
            status.connecting = true;
            status.error = XH_NETWORK_OK;
        } else xh_finish_switch();
    }
    xSemaphoreGive(lock);
    return ok;
}

bool network_claim_ota(void)
{
    xSemaphoreTake(lock, portMAX_DELAY);
#ifdef XH_BLE_CONTROL
    portENTER_CRITICAL(&button_lock);
    pair_expire(&pairing, esp_timer_get_time());
    // A cancelled/expired ticket may precede the actual AP shutdown.
    bool claimed = !pairing.deadline_us && !ap_active && !radio_busy && !bond_update &&
                   xh_claim(XH_UPDATING);
    portEXIT_CRITICAL(&button_lock);
#else
    bool claimed = !radio_busy && xh_claim(XH_UPDATING);
#endif
    xSemaphoreGive(lock);
#ifdef XH_BLE_CONTROL
    // No new peer label writes can start. Let any outstanding NVS commit
    // finish before preparing the update, outside the network lock.
    if (claimed) xh_ble_drain();
#endif
    return claimed;
}

// The caller can roll back a pending image or wait for a physical reset.
// Never interpret a read error, an incompatible record or a missing
// terminator as an unclaimed device. Do not overwrite an unreadable key.
#define XH_NETWORK_TRY(call) ESP_RETURN_ON_ERROR((call), "xh_network", "Initialization failed")

static esp_err_t read_access(void)
{
    xh_config_t config = {0};
    size_t size = sizeof(config);
    esp_err_t err = nvs_get_blob(storage, "xh_network", &config, &size);
    bool exists = err == ESP_OK;
    if (exists) {
        if (size != sizeof(config) || !memchr(config.ssid, 0, sizeof(config.ssid)) ||
            !memchr(config.password, 0, sizeof(config.password)) ||
            (!config.ssid[0] && config.password[0])) return ESP_ERR_INVALID_STATE;
    } else if (err != ESP_ERR_NVS_NOT_FOUND) return err;
#ifdef XH_BLE_CONTROL
    uint8_t flags = 0;
    err = nvs_get_u8(storage, "xh_access", &flags);
    if (err != ESP_OK && err != ESP_ERR_NVS_NOT_FOUND) return err;
    if (flags > 7 || (flags & (NO_LAN | NO_BLE)) == (NO_LAN | NO_BLE) ||
        (!exists && flags) || ((flags & NO_BLE) && !config.ssid[0])) return ESP_ERR_INVALID_STATE;
    atomic_store(&admin_set, exists);
    atomic_store(&policy, flags);
    if (!read_device_name(status.device_name)) strcpy(status.device_name, xh_name());
#endif
    saved = config;
    status.configured = exists && config.ssid[0];
    return ESP_OK;
}

static esp_err_t load_maintenance(void)
{
    uint8_t mac[6], secret[12];
    XH_NETWORK_TRY(esp_read_mac(mac, ESP_MAC_WIFI_SOFTAP));
    snprintf(maintenance.ssid, sizeof(maintenance.ssid), "XuanHui-Recovery-%02X%02X", mac[4], mac[5]);
    size_t len = sizeof(secret);
    esp_err_t err = nvs_get_blob(storage, "xh_maintenance", secret, &len);
    if (err == ESP_ERR_NVS_NOT_FOUND) {
        esp_fill_random(secret, sizeof(secret));
        XH_NETWORK_TRY(nvs_set_blob(storage, "xh_maintenance", secret, sizeof(secret)));
        XH_NETWORK_TRY(nvs_commit(storage));
    } else {
        if (err != ESP_OK) return err;
        if (len != sizeof(secret)) return ESP_ERR_INVALID_STATE;
    }
    hex_encode(secret, sizeof(secret), maintenance.password);
    return ESP_OK;
}

esp_err_t network_start(void)
{
    XH_NETWORK_TRY(nvs_open(XH_NVS, NVS_READWRITE, &storage));
    esp_err_t err = read_access();
    if (err != ESP_OK) {
        vTaskDelay(pdMS_TO_TICKS(100));
        XH_NETWORK_TRY(read_access());
    }
    lock = xSemaphoreCreateMutex();
    requests = xQueueCreate(1, sizeof(xh_config_t));
    events = xEventGroupCreate();
    XH_NETWORK_TRY(lock && requests && events ? ESP_OK : ESP_ERR_NO_MEM);
    XH_NETWORK_TRY(esp_netif_init());
    XH_NETWORK_TRY(esp_event_loop_create_default());
    sta = esp_netif_create_default_wifi_sta();
    XH_NETWORK_TRY(sta ? ESP_OK : ESP_FAIL);
    uint8_t sta_mac[6];
    XH_NETWORK_TRY(esp_read_mac(sta_mac, ESP_MAC_WIFI_STA));
    hex_encode(sta_mac, sizeof(sta_mac), device_id);
    snprintf(hostname, sizeof(hostname), XH_HOSTNAME "-%02x%02x", sta_mac[4], sta_mac[5]);
    snprintf(suffix, sizeof(suffix), " %02X%02X", sta_mac[4], sta_mac[5]);
#ifdef XH_BLE_CONTROL
    set_instance_name(status.device_name);
#else
    set_instance_name(xh_name());
#endif
    snprintf(local_address, sizeof(local_address), "%s.local", hostname);
    XH_NETWORK_TRY(esp_netif_set_hostname(sta, hostname));
    XH_NETWORK_TRY(esp_netif_create_default_wifi_ap() ? ESP_OK : ESP_FAIL);
    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    XH_NETWORK_TRY(esp_wifi_init(&init));
    XH_NETWORK_TRY(esp_wifi_set_storage(WIFI_STORAGE_RAM));
    XH_NETWORK_TRY(esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_STA_DISCONNECTED, wifi_event, NULL));
#if defined(XH_SCAN_AB) || defined(XH_SCAN_USB)
    XH_NETWORK_TRY(esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_AP_STACONNECTED, wifi_event, NULL));
    XH_NETWORK_TRY(esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_AP_STADISCONNECTED, wifi_event, NULL));
#endif
    XH_NETWORK_TRY(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP, wifi_event, NULL));
    XH_NETWORK_TRY(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_LOST_IP, wifi_event, NULL));
    XH_NETWORK_TRY(load_maintenance());
#ifdef XH_BLE_CONTROL
    XH_NETWORK_TRY(esp_wifi_set_mode(WIFI_MODE_APSTA));
    XH_NETWORK_TRY(program_ap(false) ? ESP_OK : ESP_FAIL);
    XH_NETWORK_TRY(esp_wifi_set_mode(WIFI_MODE_STA));
    if (network_lan_enabled() && !start_radio())
        ESP_LOGW("xh_network", "Station start failed, will retry");
#else
    XH_NETWORK_TRY(esp_wifi_set_mode(status.configured ? WIFI_MODE_STA : WIFI_MODE_APSTA));
    if (!status.configured) {
        uint8_t mac[6];
        wifi_config_t ap = {.ap = {.authmode = WIFI_AUTH_OPEN, .max_connection = 4}};
        XH_NETWORK_TRY(esp_read_mac(mac, ESP_MAC_WIFI_SOFTAP));
        snprintf((char *)ap.ap.ssid, sizeof(ap.ap.ssid), "XuanHui-%02X%02X", mac[4], mac[5]);
        XH_NETWORK_TRY(esp_wifi_set_config(WIFI_IF_AP, &ap));
#ifdef XH_SCAN_USB
        memcpy(usb_setup_ssid, ap.ap.ssid, sizeof(usb_setup_ssid));
#endif
        ESP_LOGI("xh_network", "Setup Wi-Fi: %s (open), http://192.168.4.1", ap.ap.ssid);
        ap_active = true;
    }
    XH_NETWORK_TRY(esp_wifi_start());
#endif
    XH_NETWORK_TRY(mdns_init());
    XH_NETWORK_TRY(mdns_hostname_set(hostname));
    mdns_txt_item_t txt[] = {{"model", XH_MODEL}, {"path", "/"}};
    XH_NETWORK_TRY(mdns_service_add(instance, "_http", "_tcp", 80, txt, 2));
    return xTaskCreate(network_worker, "xh_wifi", 5120, NULL, 4, NULL) == pdPASS ?
           ESP_OK : ESP_ERR_NO_MEM;
}

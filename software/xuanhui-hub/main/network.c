#include "identity.h"
#include <stdio.h>
#include <string.h>
#include "xuanhui-hub.h"
#include "settings-store.h"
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

static SemaphoreHandle_t lock;
static QueueHandle_t requests;
static EventGroupHandle_t events;
static esp_netif_t *sta;
static nvs_handle_t storage;
static xh_config_t saved;
static network_status_t status;
static maintenance_ap_t maintenance;
static bool radio_busy;
static bool ap_active;
static const EventBits_t GOT_IP = BIT0, DISCONNECTED = BIT1;
static const int64_t MAINTENANCE_DELAY_US = 15000000;
static char hostname[sizeof(XH_HOSTNAME "-ffff")] = XH_HOSTNAME;
static const char *device_name = XH_NAME;
static char instance[sizeof(XH_NAME_EN " ffff")];
static char local_address[sizeof(XH_HOSTNAME "-ffff.local")];

void xh_set_language(bool english) { device_name = english ? XH_NAME_EN : XH_NAME; }
const char *xh_name(void) { return device_name; }
const char *xh_instance_name(void) { return instance; }
const char *xh_local_address(void) { return local_address; }

static void wifi_event(void *arg, esp_event_base_t base, int32_t id, void *data)
{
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
    EventBits_t result = xEventGroupWaitBits(events, GOT_IP | DISCONNECTED, pdTRUE, pdFALSE,
                                              pdMS_TO_TICKS(20000));
    wifi_ap_record_t current;
    return (result & GOT_IP) && !(result & DISCONNECTED) &&
           esp_wifi_sta_get_ap_info(&current) == ESP_OK &&
           !strcmp((char *)current.ssid, config->ssid) &&
           esp_netif_get_ip_info(sta, info) == ESP_OK && info->ip.addr;
}

static bool begin_radio(xh_operation_t expected)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool allowed = !radio_busy && xh_operation() == expected;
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

static void close_ap(void)
{
    if (esp_wifi_set_mode(WIFI_MODE_STA) != ESP_OK) return;
    ap_active = false;
    xSemaphoreTake(lock, portMAX_DELAY);
    status.recovery_ap = false;
    xSemaphoreGive(lock);
}

static void network_worker(void *arg)
{
    int64_t next_retry = 0, offline_since = 0;
    xh_config_t candidate;
    while (true) {
        bool requested = xQueueReceive(requests, &candidate, pdMS_TO_TICKS(500)) == pdTRUE;
        network_status_t view;
        network_status(&view);
        int64_t now = esp_timer_get_time();
        if (!view.configured || view.ip[0]) offline_since = 0;
        else if (!offline_since) offline_since = now;
        if (!requested) {
            if (view.configured && ap_active && (view.ip[0] || !view.recovery_ap) &&
                begin_radio(XH_NORMAL)) {
                close_ap();
                finish_radio(false);
            }
            if (offline_since && !ap_active && now - offline_since >= MAINTENANCE_DELAY_US &&
                begin_radio(XH_NORMAL)) {
                open_maintenance();
                finish_radio(false);
            }
            if (view.ip[0] || !view.configured || now < next_retry ||
                (ap_active && maintenance_has_clients())) continue;
        }
        if (!begin_radio(requested ? XH_SWITCHING : XH_NORMAL)) continue;
        xSemaphoreTake(lock, portMAX_DELAY);
        if (!requested) candidate = saved;
        xSemaphoreGive(lock);
        esp_netif_ip_info_t info = {0};
        bool connected = connect_station(&candidate, &info);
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
        if (requested && connected) {
            committed = settings_network_commit(storage, &candidate, sizeof(candidate)) == ESP_OK;
        }
        if (requested) {
            if (committed) {
                saved = candidate;
                status.configured = true;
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
        if (committed && ap_active) {
            // Let the phone's one-second status poll receive the new LAN address.
            vTaskDelay(pdMS_TO_TICKS(2000));
            network_status(&view);
            if ((view.ip[0] || !view.recovery_ap) && xh_operation() != XH_RESETTING) close_ap();
        } else if (!committed) {
            esp_wifi_disconnect();
        }
        finish_radio(requested);
        // Restore the known-good station promptly after a failed change.
        // Subsequent failures still back off while local lighting keeps running.
        next_retry = requested && !committed && view.configured ? 0 : esp_timer_get_time() + 5000000;
    }
}

void network_forget(void)
{
    xSemaphoreTake(lock, portMAX_DELAY);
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
    bool exists = status.configured && xh_operation() != XH_RESETTING;
    *out = saved.admin;
    xSemaphoreGive(lock);
    return exists;
}

bool network_maintenance_ap(maintenance_ap_t *out)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool available = status.configured && xh_operation() != XH_RESETTING;
    if (available) *out = maintenance;
    xSemaphoreGive(lock);
    return available;
}

bool network_submit(const xh_config_t *candidate, bool was_configured)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool ok = false;
    if (status.configured == was_configured && !radio_busy && xh_claim(XH_SWITCHING)) {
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
    bool claimed = !radio_busy && xh_claim(XH_UPDATING);
    xSemaphoreGive(lock);
    return claimed;
}

static void load_maintenance(void)
{
    uint8_t mac[6], secret[12];
    ESP_ERROR_CHECK(esp_read_mac(mac, ESP_MAC_WIFI_SOFTAP));
    snprintf(maintenance.ssid, sizeof(maintenance.ssid), "XuanHui-Recovery-%02X%02X", mac[4], mac[5]);
    size_t len = sizeof(secret);
    esp_err_t err = nvs_get_blob(storage, "xh_maintenance", secret, &len);
    if (err == ESP_ERR_NVS_TYPE_MISMATCH) ESP_ERROR_CHECK(nvs_erase_key(storage, "xh_maintenance"));
    else if (err != ESP_ERR_NVS_NOT_FOUND && err != ESP_ERR_NVS_INVALID_LENGTH) ESP_ERROR_CHECK(err);
    if (err != ESP_OK || len != sizeof(secret)) {
        esp_fill_random(secret, sizeof(secret));
        ESP_ERROR_CHECK(nvs_set_blob(storage, "xh_maintenance", secret, sizeof(secret)));
        ESP_ERROR_CHECK(nvs_commit(storage));
    }
    hex_encode(secret, sizeof(secret), maintenance.password);
}

void network_start(void)
{
    ESP_ERROR_CHECK(nvs_open(XH_NVS, NVS_READWRITE, &storage));
    size_t size = sizeof(saved);
    esp_err_t err = nvs_get_blob(storage, "xh_network", &saved, &size);
    if (err != ESP_ERR_NVS_NOT_FOUND) ESP_ERROR_CHECK(err);
    status.configured = err == ESP_OK && size == sizeof(saved) && saved.ssid[0];
    lock = xSemaphoreCreateMutex();
    requests = xQueueCreate(1, sizeof(xh_config_t));
    events = xEventGroupCreate();
    ESP_ERROR_CHECK(lock && requests && events ? ESP_OK : ESP_ERR_NO_MEM);
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    sta = esp_netif_create_default_wifi_sta();
    ESP_ERROR_CHECK(sta ? ESP_OK : ESP_FAIL);
#ifdef XH_MULTI_DEVICE
    uint8_t sta_mac[6];
    ESP_ERROR_CHECK(esp_read_mac(sta_mac, ESP_MAC_WIFI_STA));
    snprintf(hostname, sizeof(hostname), XH_HOSTNAME "-%02x%02x", sta_mac[4], sta_mac[5]);
    snprintf(instance, sizeof(instance), "%s %02x%02x", device_name, sta_mac[4], sta_mac[5]);
#else
    strlcpy(instance, device_name, sizeof(instance));
#endif
    snprintf(local_address, sizeof(local_address), "%s.local", hostname);
    ESP_ERROR_CHECK(esp_netif_set_hostname(sta, hostname));
    ESP_ERROR_CHECK(esp_netif_create_default_wifi_ap() ? ESP_OK : ESP_FAIL);
    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&init));
    ESP_ERROR_CHECK(esp_wifi_set_storage(WIFI_STORAGE_RAM));
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_STA_DISCONNECTED, wifi_event, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP, wifi_event, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_LOST_IP, wifi_event, NULL));
    ESP_ERROR_CHECK(esp_wifi_set_mode(status.configured ? WIFI_MODE_STA : WIFI_MODE_APSTA));
    if (!status.configured) {
        uint8_t mac[6];
        wifi_config_t ap = {.ap = {.authmode = WIFI_AUTH_OPEN, .max_connection = 4}};
        ESP_ERROR_CHECK(esp_read_mac(mac, ESP_MAC_WIFI_SOFTAP));
        snprintf((char *)ap.ap.ssid, sizeof(ap.ap.ssid), "XuanHui-%02X%02X", mac[4], mac[5]);
        ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_AP, &ap));
        ESP_LOGI("xh_network", "Setup Wi-Fi: %s (open), http://192.168.4.1", ap.ap.ssid);
        ap_active = true;
    }
    ESP_ERROR_CHECK(esp_wifi_start());
    load_maintenance();
    ESP_ERROR_CHECK(mdns_init());
    ESP_ERROR_CHECK(mdns_hostname_set(hostname));
    mdns_txt_item_t txt[] = {{"model", XH_MODEL}, {"path", "/"}};
    ESP_ERROR_CHECK(mdns_service_add(instance, "_http", "_tcp", 80, txt, 2));
    ESP_ERROR_CHECK(xTaskCreate(network_worker, "xh_wifi", 5120, NULL, 4, NULL) == pdPASS ?
                    ESP_OK : ESP_ERR_NO_MEM);
}

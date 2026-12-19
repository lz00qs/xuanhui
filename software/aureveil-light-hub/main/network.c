#include <stdio.h>
#include <string.h>
#include "hub.h"
#include "settings_store.h"
#include "esp_event.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_netif.h"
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
static hub_config_t saved;
static network_status_t status;
static bool closing_setup_ap;
static const EventBits_t GOT_IP = BIT0, DISCONNECTED = BIT1;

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

static bool connect_station(const hub_config_t *config, esp_netif_ip_info_t *info)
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

static void network_worker(void *arg)
{
    int64_t next_retry = 0;
    hub_config_t candidate;
    while (true) {
        bool requested = xQueueReceive(requests, &candidate, pdMS_TO_TICKS(500)) == pdTRUE;
        network_status_t view;
        network_status(&view);
        int64_t now = esp_timer_get_time();
        if (!requested && (view.ip[0] || !view.configured || now < next_retry)) continue;
        xSemaphoreTake(lock, portMAX_DELAY);
        if (!requested) candidate = saved;
        xSemaphoreGive(lock);
        if (hub_operation() == HUB_RESETTING) continue;
        esp_netif_ip_info_t info = {0};
        bool connected = connect_station(&candidate, &info);
        // Serialize the final admission check, NVS commit and RAM publication
        // with network_forget(). A late connect cannot resurrect credentials.
        xSemaphoreTake(lock, portMAX_DELAY);
        if (hub_operation() == HUB_RESETTING) {
            xSemaphoreGive(lock);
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
                closing_setup_ap = !view.configured;
            } else {
                strlcpy(status.error, connected ? "保存配置失败，请重试。" :
                    "无法连接到此网络，请核对 Wi-Fi 密码、信号及路由器设置。", sizeof(status.error));
            }
            status.connecting = false;
        }
        if (committed) {
            snprintf(status.ip, sizeof(status.ip), IPSTR, IP2STR(&info.ip));
            strlcpy(status.ssid, candidate.ssid, sizeof(status.ssid));
        } else status.ip[0] = 0;
        xSemaphoreGive(lock);
        if (committed) ESP_LOGI("hub", "LAN address: http://" IPSTR, IP2STR(&info.ip));
        if (requested && committed && !view.configured) {
            // Let the phone's one-second status poll receive the new LAN address.
            vTaskDelay(pdMS_TO_TICKS(2000));
            if (hub_operation() != HUB_RESETTING) ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_STA));
            xSemaphoreTake(lock, portMAX_DELAY);
            closing_setup_ap = false;
            xSemaphoreGive(lock);
        } else if (!committed) {
            esp_wifi_disconnect();
        }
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
    bool exists = status.configured && hub_operation() != HUB_RESETTING;
    *out = saved.admin;
    xSemaphoreGive(lock);
    return exists;
}

bool network_submit(const hub_config_t *candidate, bool was_configured)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool ok = hub_operation() == HUB_NORMAL && status.configured == was_configured && !status.connecting &&
              xQueueSend(requests, candidate, 0) == pdTRUE;
    if (ok) {
        status.connecting = true;
        status.error[0] = 0;
    }
    xSemaphoreGive(lock);
    return ok;
}

bool network_claim_ota(void)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    bool claimed = !status.connecting && !closing_setup_ap && hub_claim(HUB_UPDATING);
    xSemaphoreGive(lock);
    return claimed;
}

void network_start(void)
{
    ESP_ERROR_CHECK(nvs_open("hub", NVS_READWRITE, &storage));
    size_t size = sizeof(saved);
    esp_err_t err = nvs_get_blob(storage, "network", &saved, &size);
    if (err != ESP_ERR_NVS_NOT_FOUND) ESP_ERROR_CHECK(err);
    status.configured = err == ESP_OK && size == sizeof(saved) && saved.ssid[0];
    lock = xSemaphoreCreateMutex();
    requests = xQueueCreate(1, sizeof(hub_config_t));
    events = xEventGroupCreate();
    ESP_ERROR_CHECK(lock && requests && events ? ESP_OK : ESP_ERR_NO_MEM);
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    sta = esp_netif_create_default_wifi_sta();
    ESP_ERROR_CHECK(sta ? ESP_OK : ESP_FAIL);
    if (!status.configured)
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
        snprintf((char *)ap.ap.ssid, sizeof(ap.ap.ssid), "Aureveil-Hub-%02X%02X", mac[4], mac[5]);
        ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_AP, &ap));
        ESP_LOGI("hub", "Setup Wi-Fi: %s (open), http://192.168.4.1", ap.ap.ssid);
    }
    ESP_ERROR_CHECK(esp_wifi_start());
    ESP_ERROR_CHECK(mdns_init());
    ESP_ERROR_CHECK(mdns_hostname_set("aureveil-hub"));
    ESP_ERROR_CHECK(mdns_service_add("Aureveil Light Hub", "_http", "_tcp", 80, NULL, 0));
    ESP_ERROR_CHECK(xTaskCreate(network_worker, "hub_wifi", 5120, NULL, 4, NULL) == pdPASS ?
                    ESP_OK : ESP_ERR_NO_MEM);
}

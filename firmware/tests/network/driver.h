#pragma once
#include <assert.h>
#include <stdint.h>
#include <string.h>
#include "esp_err.h"
#include "nvs.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"

#define ESP_LOGW ESP_LOGE
#define ESP_RETURN_ON_ERROR(call, ...) do { esp_err_t rc = (call); if (rc != ESP_OK) return rc; } while (0)
enum { ESP_ERR_NO_MEM = 10, ESP_ERR_NVS_INVALID_LENGTH = 22 };
void esp_fill_random(void *bytes, size_t size);
#if !defined(__APPLE__) && !defined(__FreeBSD__)
static inline size_t test_strlcpy(char *out, const char *in, size_t cap)
{
    size_t n = strlen(in);
    assert(n < cap);
    memcpy(out, in, n + 1);
    return n;
}
#define strlcpy test_strlcpy
#endif

enum { pdFALSE, pdTRUE, pdPASS = 1, BIT0 = 1, BIT1 = 2 };
#define pdMS_TO_TICKS(ms) (ms)
typedef uint32_t EventBits_t;
typedef EventBits_t *EventGroupHandle_t;
EventGroupHandle_t xEventGroupCreate(void);
#define xEventGroupGetBits(g) (*(g))
#define xEventGroupSetBits(g, set) (*(g) |= (set))
#define xEventGroupClearBits(g, mask) (*(g) &= ~(mask))
EventBits_t xEventGroupWaitBits(EventGroupHandle_t g, EventBits_t mask, bool clear, bool all, unsigned ms);
void xQueueReset(QueueHandle_t q);
void vTaskDelay(unsigned ms);
int xTaskCreate(void (*task)(void *), const char *name, unsigned stack, void *arg, int prio, void *handle);

typedef int esp_event_base_t;
typedef int esp_netif_t;
typedef struct { struct { unsigned addr; } ip; } esp_netif_ip_info_t;
typedef struct { esp_netif_ip_info_t ip_info; } ip_event_got_ip_t;
typedef struct { const char *key, *value; } mdns_txt_item_t;
typedef struct { int mode; } wifi_init_config_t;
typedef union {
    struct { unsigned char ssid[32], password[64]; int authmode, max_connection; } ap;
    struct {
        unsigned char ssid[32], password[64];
        int failure_retry_cnt;
        struct { int authmode; } threshold;
    } sta;
} wifi_config_t;
typedef struct { unsigned char ssid[33]; } wifi_ap_record_t;
typedef struct { unsigned num; } wifi_sta_list_t;
enum {
    WIFI_EVENT, IP_EVENT, WIFI_EVENT_STA_DISCONNECTED, IP_EVENT_STA_GOT_IP, IP_EVENT_STA_LOST_IP,
    WIFI_AUTH_OPEN, WIFI_AUTH_WPA_PSK, WIFI_AUTH_WPA2_PSK, WIFI_IF_AP, WIFI_IF_STA,
    WIFI_MODE_STA, WIFI_MODE_APSTA, ESP_MAC_WIFI_SOFTAP, ESP_MAC_WIFI_STA, WIFI_STORAGE_RAM
};
#define IPSTR "%u"
#define IP2STR(ip) ((ip)->addr)
#define WIFI_INIT_CONFIG_DEFAULT() ((wifi_init_config_t){0})
#define esp_netif_init() ESP_OK
#define esp_event_loop_create_default() ESP_OK
#define esp_netif_create_default_wifi_sta() ((esp_netif_t *)1)
#define esp_netif_create_default_wifi_ap() ((esp_netif_t *)2)
#define esp_netif_set_hostname(iface, name) ESP_OK
#define esp_wifi_init(config) ((void)(config), ESP_OK)
#define esp_wifi_set_storage(storage) ESP_OK
#define esp_event_handler_register(base, id, handler, ctx) ((void)(handler), ESP_OK)
#define mdns_init() ESP_OK
#define mdns_hostname_set(hostname) ESP_OK
esp_err_t mdns_service_instance_name_set(const char *service, const char *proto, const char *instance);
esp_err_t test_mdns_start(const char *instance);
#define mdns_service_add(instance, service, proto, port, txt, n) ((void)(txt), test_mdns_start(instance))
static inline esp_err_t esp_read_mac(uint8_t *mac, int iface)
{
    const uint8_t sta[] = {0x00, 0x11, 0xa2, 0x33, 0xe4, 0xf5};
    if (iface == ESP_MAC_WIFI_STA) memcpy(mac, sta, sizeof(sta));
    else memset(mac, 1, sizeof(sta));
    return ESP_OK;
}
esp_err_t esp_wifi_set_mode(int mode);
esp_err_t esp_wifi_set_config(int iface, const wifi_config_t *cfg);
esp_err_t esp_wifi_start(void);
esp_err_t esp_wifi_stop(void);
esp_err_t esp_wifi_disconnect(void);
esp_err_t esp_wifi_connect(void);
esp_err_t esp_wifi_sta_get_ap_info(wifi_ap_record_t *ap);
esp_err_t esp_netif_get_ip_info(esp_netif_t *sta, esp_netif_ip_info_t *info);
esp_err_t esp_wifi_ap_get_sta_list(wifi_sta_list_t *stations);

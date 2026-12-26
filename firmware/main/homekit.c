#include "homekit.h"
#include "homekit-store.h"
#include "xuanhui-hub.h"
#include "identity.h"
#include "power.h"
#include "pd.h"
#include "settings.h"
#include "esp_app_desc.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "hap.h"
#include "hap_apple_chars.h"
#include "hap_apple_servs.h"
#include "hap_platform_httpd.h"
#include "lwip/sockets.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// Small extensions to the pinned SDK. Only access live HAP objects on its
// HTTP server task. The power task never waits on this task or the network.
int hap_xh_publish(bool enable);
int hap_xh_rename(const char *name);
int hap_xh_sessions(void);
void hap_xh_retry_notifications(void);
int hap_char_correct(hap_char_t *hc, hap_val_t *val);
char *hap_get_acc_id(void);

_Static_assert(CONFIG_HAP_HTTP_SERVER_PORT == 5556 && CONFIG_HAP_HTTP_CONTROL_PORT == 32861,
               "Check HAP HTTP ports in sdkconfig");
_Static_assert(CONFIG_LWIP_MAX_SOCKETS >= 6 + 5 + CONFIG_HAP_HTTP_MAX_OPEN_SOCKETS,
               "Reserve two HTTP servers' internal sockets and Web clients");

static hap_char_t *chars[HK_FIELDS];
static char serial[13], payload[24];
static homekit_setup_t setup;
static atomic_bool initialized, enabled, started, online, fault, queued;
static atomic_uint controllers, sessions, http_stack, worker_stack, boot_heap;
static atomic_uint pairing_min;
static char published_ip[16]; // HAP HTTP task after startup
static httpd_handle_t server;

static bool connected(network_status_t *net)
{
    network_status(net);
    return enabled && net->configured && !net->connecting && net->ip[0] &&
           xh_operation() == XH_NORMAL && homekit_store_healthy();
}

static bool available(void)
{
    network_status_t net;
    return online && connected(&net) && !strcmp(net.ip, published_ip);
}

// HAP listens on a separate port. Refuse connections on the maintenance AP
// and while withdrawing a service, including IPv4-mapped dual-stack sockets.
esp_err_t homekit_accept(httpd_handle_t hd, int fd)
{
    struct sockaddr_storage addr;
    socklen_t len = sizeof(addr);
    if (!available() || getsockname(fd, (struct sockaddr *)&addr, &len)) return ESP_FAIL;
    uint32_t ip = inet_addr(published_ip);
    if (addr.ss_family == AF_INET)
        return ((struct sockaddr_in *)&addr)->sin_addr.s_addr == ip ? ESP_OK : ESP_FAIL;
#if CONFIG_LWIP_IPV6
    if (addr.ss_family == AF_INET6) {
        struct in6_addr *a = &((struct sockaddr_in6 *)&addr)->sin6_addr;
        if (IN6_IS_ADDR_V4MAPPED(a) && !memcmp(&a->s6_addr[12], &ip, 4)) return ESP_OK;
    }
#endif
    return ESP_FAIL;
}

static int identify(hap_acc_t *acc)
{
    return available() && power_identify() ? HAP_SUCCESS : HAP_FAIL;
}

static void sync_target(light_target_t t, const homekit_write_t *w, bool rejected)
{
    int values[] = {t.on, t.brightness_pct, homekit_mired(t.cct_k)};
    for (unsigned i = 0; i < HK_FIELDS; ++i) {
        hap_val_t val = {.i = values[i]};
        if (i == HK_ON) val.b = t.on;
        bool written = w && (w->present & (1u << i));
        if (written && (rejected || w->values[i] != values[i])) {
            hap_char_correct(chars[i], &val);
        } else {
            const hap_val_t *old = hap_char_get_val(chars[i]);
            if (written || (i == HK_ON ? old->b != val.b : old->i != val.i))
                hap_char_update_val(chars[i], &val);
        }
    }
}

static int write_light(hap_write_data_t data[], int count, void *priv, void *session)
{
    homekit_write_t w = {0};
    hap_status_t status = HAP_STATUS_SUCCESS;
    for (int j = 0; j < count; ++j) {
        unsigned i = 0;
        while (i < HK_FIELDS && chars[i] != data[j].hc) ++i;
        int value = i == HK_ON ? data[j].val.b : data[j].val.i;
        if (!homekit_field(&w, i, value)) status = HAP_STATUS_VAL_INVALID;
    }
    light_view_t view;
    light_patch_t patch = homekit_patch(&w);
    if (status == HAP_STATUS_SUCCESS && (!available() || !power_light_view(&patch, &view)))
        status = HAP_STATUS_RES_BUSY;
    if (status != HAP_STATUS_SUCCESS) power_light_view(NULL, &view);
    sync_target(view.target, &w, status != HAP_STATUS_SUCCESS);
    for (int j = 0; j < count; ++j) *data[j].status = status;
    return status == HAP_STATUS_SUCCESS ? HAP_SUCCESS : HAP_FAIL;
}

static void accessory_event(hap_event_t event, void *arg)
{
    if (event == HAP_EVENT_CTRL_PAIRED || event == HAP_EVENT_CTRL_UNPAIRED)
        controllers = hap_get_paired_controller_count();
    // This low watermark includes the initial SRP exchange before the SDK
    // emits PAIRING_STARTED. It may also include earlier activity since boot.
    if (event == HAP_EVENT_CTRL_PAIRED) pairing_min = esp_get_minimum_free_heap_size();
}

static bool start_accessory(const char *ip)
{
    if (homekit_store_setup(&setup) != ESP_OK) return false;
    hap_set_debug_level(HAP_DEBUG_LEVEL_WARN);
    hap_cfg_t config;
    hap_get_config(&config);
    config.unique_param = UNIQUE_NONE;
    config.task_priority = 3;
    if (hap_set_config(&config) || hap_init(HAP_TRANSPORT_WIFI) || !homekit_store_healthy())
        return false;
    controllers = hap_get_paired_controller_count();
    hap_register_event_handler(accessory_event);
    hap_set_setup_code(setup.code);
    if (hap_set_setup_id(setup.id)) return false;
    char *uri = esp_hap_get_setup_payload(setup.code, setup.id, false, HAP_CID_LIGHTING);
    if (!uri) return false;
    strlcpy(payload, uri, sizeof(payload));
    free(uri);
    if (strlen(payload) != 20) return false;

    const char *version = esp_app_get_description()->version;
    char name[XH_INSTANCE_NAME_MAX + 1];
    xh_instance_name(name);
    hap_acc_cfg_t cfg = {
        .name = name, .manufacturer = XH_MANUFACTURER, .model = XH_MODEL,
        .serial_num = serial,
        .fw_rev = (char *)version, .hw_rev = "1.0", .pv = "1.1",
        .cid = HAP_CID_LIGHTING, .identify_routine = identify,
    };
    light_view_t view;
    power_light_view(NULL, &view);
    hap_acc_t *acc = hap_acc_create(&cfg);
    hap_serv_t *light = hap_serv_lightbulb_create(view.target.on);
    if (!acc || !light) return false;
    chars[HK_ON] = hap_serv_get_char_by_uuid(light, HAP_CHAR_UUID_ON);
    chars[HK_BRIGHTNESS] = hap_char_brightness_create(view.target.brightness_pct);
    chars[HK_TEMPERATURE] = hap_char_color_temperature_create(homekit_mired(view.target.cct_k));
    if (!chars[HK_ON] || !chars[HK_BRIGHTNESS] || !chars[HK_TEMPERATURE]) return false;
    hap_char_int_set_constraints(chars[HK_TEMPERATURE], 200, 370, 1);
    if (hap_serv_add_char(light, chars[HK_BRIGHTNESS]) ||
        hap_serv_add_char(light, chars[HK_TEMPERATURE]) || hap_acc_add_serv(acc, light))
        return false;
    hap_serv_set_write_cb(light, write_light);
    hap_add_accessory(acc);
    strlcpy(published_ip, ip, sizeof(published_ip));
    if (hap_start() || !homekit_store_healthy()) return false;
    server = *hap_platform_httpd_get_handle();
    online = true;
    started = true;
    return true;
}

static void refresh(void *arg)
{
    network_status_t net;
    // If withdrawal failed, finish it before republishing even when the
    // station already recovered its old IP.
    bool up = connected(&net) && (online || !published_ip[0]);
    homekit_action_t action = homekit_action(true, fault, up, published_ip, net.ip);
    if (action == HK_WITHDRAW) {
        online = false;
        int sockets[CONFIG_HAP_HTTP_MAX_OPEN_SOCKETS];
        size_t n = CONFIG_HAP_HTTP_MAX_OPEN_SOCKETS;
        if (httpd_get_client_list(server, &n, sockets) == ESP_OK)
            for (size_t i = 0; i < n; ++i) shutdown(sockets[i], SHUT_RDWR);
        if (hap_xh_publish(false) == HAP_SUCCESS) published_ip[0] = 0;
    } else if (action == HK_SYNC || action == HK_PUBLISH) {
        // The HAP HTTP task owns the characteristic database. Keep sessions
        // open on rename, and apply any offline change before re-announcing.
        char name[XH_INSTANCE_NAME_MAX + 1];
        xh_instance_name(name);
        if (hap_xh_rename(name) == HAP_SUCCESS && action == HK_PUBLISH &&
            hap_xh_publish(true) == HAP_SUCCESS) {
            strlcpy(published_ip, net.ip, sizeof(published_ip));
            online = true;
        }
    }
    controllers = hap_get_paired_controller_count();
    sessions = hap_xh_sessions();
    if (online) {
        hap_xh_retry_notifications();
        light_view_t view;
        power_light_view(NULL, &view);
        sync_target(view.target, NULL, false);
    }
    http_stack = uxTaskGetStackHighWaterMark(NULL);
    queued = false;
}

static void worker(void *arg)
{
    for (;;) {
        network_status_t net = {0};
        bool ready = !started && connected(&net);
        if (!started && homekit_action(false, fault, ready, "", net.ip) == HK_START) {
            // hap_deinit() in this SDK is a stub. Never duplicate a partially
            // initialized database or loop. Leave Web, local controls and OTA up.
            if (!start_accessory(net.ip)) {
                fault = true;
                ESP_LOGE("xh_homekit", "HAP startup failed, Web management remains available");
                vTaskDelete(NULL);
                return;
            }
            boot_heap = esp_get_free_heap_size();
        }
        if (started && !atomic_exchange(&queued, true) &&
            httpd_queue_work(server, refresh, NULL) != ESP_OK) queued = false;
        worker_stack = uxTaskGetStackHighWaterMark(NULL);
        vTaskDelay(pdMS_TO_TICKS(started ? 120 : 500));
    }
}

bool homekit_english(void)
{
    return homekit_store_english();
}

void homekit_start(void)
{
    uint8_t mac[6];
    bool enable;
    if (esp_read_mac(mac, ESP_MAC_WIFI_STA) != ESP_OK || homekit_store_init(&enable) != ESP_OK) {
        fault = true;
        return;
    }
    hex_encode(mac, sizeof(mac), serial);
    enabled = enable;
    initialized = true;
    if (xTaskCreate(worker, "xh_hap", 6144, NULL, 3, NULL) != pdPASS) fault = true;
}

bool homekit_enable(bool enable)
{
    if (!initialized || homekit_store_enable(enable) != ESP_OK) return false;
    enabled = enable;
    return true;
}

// Hold the same update fence through shutdown, the final NVS commit and
// reboot. A language change never clears controllers or setup material.
static bool begin_restart(void)
{
    if (!initialized || !network_claim_ota()) return false;
    unsigned generation = xh_ota_generation();
    if (pd_wait_request_idle() != ESP_OK || power_wait_idle(generation) != ESP_OK ||
        settings_wait_ota(generation) != ESP_OK || power_wait_idle(generation) != ESP_OK) {
        xh_ota_failed();
        return false;
    }
    return true;
}

static bool finish_restart(esp_err_t result)
{
    if (result != ESP_OK) {
        xh_ota_failed();
        return false;
    }
    online = false;
    return true;
}

bool homekit_set_language(const char *language)
{
    if (!language || (strcmp(language, "zh") && strcmp(language, "en"))) return false;
    return begin_restart() && finish_restart(homekit_store_language(!strcmp(language, "en")));
}

bool homekit_unpair(void)
{
    if (!started || !enabled || !controllers) return false;
    return begin_restart() && finish_restart(homekit_store_unpair());
}

cJSON *homekit_status(void)
{
    cJSON *o = cJSON_CreateObject();
    if (!o) return NULL;
    bool active = started && enabled && online && homekit_store_healthy();
    unsigned paired = controllers;
    char name[XH_INSTANCE_NAME_MAX + 1];
    xh_instance_name(name);
    cJSON_AddStringToObject(o, "name", name);
    cJSON_AddStringToObject(o, "language", !strcmp(xh_name(), XH_NAME_EN) ? "en" : "zh");
    cJSON_AddStringToObject(o, "instance", name);
    cJSON_AddStringToObject(o, "model", XH_MODEL);
    cJSON_AddStringToObject(o, "manufacturer", XH_MANUFACTURER);
    cJSON_AddBoolToObject(o, "enabled", enabled);
    cJSON_AddBoolToObject(o, "online", active);
    cJSON_AddBoolToObject(o, "failed", fault || !homekit_store_healthy());
    cJSON_AddBoolToObject(o, "paired", paired > 0);
    cJSON_AddNumberToObject(o, "controllers", paired);
    cJSON_AddNumberToObject(o, "sessions", active ? sessions : 0);
    if (started) cJSON_AddStringToObject(o, "id", hap_get_acc_id());
    if (active && !paired) {
        cJSON_AddStringToObject(o, "code", setup.code);
        cJSON_AddStringToObject(o, "payload", payload);
    }
    cJSON_AddNumberToObject(o, "start_heap", boot_heap);
    cJSON_AddNumberToObject(o, "pairing_min", pairing_min);
    cJSON_AddNumberToObject(o, "free_heap", esp_get_free_heap_size());
    cJSON_AddNumberToObject(o, "min_heap", esp_get_minimum_free_heap_size());
    cJSON_AddNumberToObject(o, "largest", heap_caps_get_largest_free_block(MALLOC_CAP_8BIT));
    cJSON_AddNumberToObject(o, "http_stack", http_stack);
    cJSON_AddNumberToObject(o, "worker_stack", worker_stack);
    TaskHandle_t loop = started ? xTaskGetHandle("hap-loop") : NULL;
    if (loop) cJSON_AddNumberToObject(o, "loop_stack", uxTaskGetStackHighWaterMark(loop));
    return o;
}

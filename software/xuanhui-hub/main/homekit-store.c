#include "homekit-store.h"
#include "identity.h"
#include "settings-store.h"
#include "esp_random.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "hap_platform_keystore.h"
#include <stdatomic.h>
#include <string.h>

// The application owns NVS initialization and reset. No partition operations
// are delegated to the SDK. Serialize even SDK writes with the SW1 erase.
static SemaphoreHandle_t lock;
static atomic_bool failed;

// Read once before the radio starts. A missing or damaged optional language
// preference must not affect pairing credentials or block maintenance.
bool homekit_store_english(void)
{
    nvs_handle_t h;
    if (nvs_open(XH_NVS_HOMEKIT, NVS_READONLY, &h) != ESP_OK) return false;
    uint8_t value = 0;
    esp_err_t err = nvs_get_u8(h, "xh_language", &value);
    nvs_close(h);
    return err == ESP_OK && value == 1;
}

esp_err_t homekit_store_init(bool *enabled)
{
    lock = xSemaphoreCreateMutex();
    if (!lock) return ESP_ERR_NO_MEM;
    nvs_handle_t h;
    esp_err_t err = nvs_open(XH_NVS_HOMEKIT, NVS_READONLY, &h);
    uint8_t value = 1;
    if (err == ESP_OK) {
        err = nvs_get_u8(h, "xh_enabled", &value);
        nvs_close(h);
    }
    if (err != ESP_OK && err != ESP_ERR_NVS_NOT_FOUND) return err;
    if (value > 1) return ESP_ERR_INVALID_STATE;
    *enabled = value;
    return ESP_OK;
}

void homekit_store_drain(void)
{
    // XH_RESETTING is terminal and rejects all subsequent commits.
    if (lock) {
        xSemaphoreTake(lock, portMAX_DELAY);
        xSemaphoreGive(lock);
    }
}

static esp_err_t open_writer(xh_operation_t owner, nvs_handle_t *h)
{
    if (xh_operation() != owner) return ESP_ERR_INVALID_STATE;
    return nvs_open(XH_NVS_HOMEKIT, NVS_READWRITE, h);
}

static esp_err_t write_flag(const char *key, bool value, xh_operation_t owner)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    nvs_handle_t h;
    esp_err_t err = open_writer(owner, &h);
    if (err == ESP_OK) {
        err = nvs_set_u8(h, key, value);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    xSemaphoreGive(lock);
    return err;
}

esp_err_t homekit_store_enable(bool enabled)
{
    return write_flag("xh_enabled", enabled, XH_NORMAL);
}

esp_err_t homekit_store_language(bool english)
{
    return write_flag("xh_language", english, XH_UPDATING);
}

esp_err_t homekit_store_setup(homekit_setup_t *out)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    nvs_handle_t h;
    esp_err_t err = open_writer(XH_NORMAL, &h);
    if (err == ESP_OK) {
        size_t size = sizeof(*out);
        err = nvs_get_blob(h, "xh_setup_v1", out, &size);
        if (err == ESP_ERR_NVS_NOT_FOUND) {
            err = homekit_generate(out, esp_random) ?
                  nvs_set_blob(h, "xh_setup_v1", out, sizeof(*out)) : ESP_FAIL;
            if (err == ESP_OK) err = nvs_commit(h);
        } else if (err == ESP_OK && (size != sizeof(*out) || !homekit_valid(out))) {
            err = ESP_ERR_INVALID_STATE;
        }
        nvs_close(h);
    }
    xSemaphoreGive(lock);
    return err;
}

bool homekit_store_healthy(void) { return !atomic_load(&failed); }

char *hap_platform_keystore_get_nvs_partition_name(void) { return "nvs"; }
char *hap_platform_keystore_get_factory_nvs_partition_name(void) { return "unused"; }
int hap_platform_keystore_init_partition(const char *part, bool read_only)
{
    return !read_only && !strcmp(part, "nvs") ? 0 : -1;
}

// The SDK requests its own logical namespaces. All physical reads, writes,
// deletes and resets must agree on the device's namespaced pairing store.
static const char *hap_namespace(const char *part, const char *space)
{
    if (strcmp(part, "nvs")) return NULL;
    if (!strcmp(space, "hap_main")) return XH_NVS_HAP_MAIN;
    if (!strcmp(space, "hap_ctrl")) return XH_NVS_HAP_CTRL;
    return NULL;
}

int hap_platform_keystore_get(const char *part, const char *space, const char *key,
                              uint8_t *val, size_t *size)
{
    const char *physical = hap_namespace(part, space);
    if (!physical) return -1;
    nvs_handle_t h;
    esp_err_t err = nvs_open(physical, NVS_READONLY, &h);
    if (err == ESP_OK) {
        size_t expected = *size;
        err = nvs_get_blob(h, key, val, size);
        if (err == ESP_OK && !strcmp(space, "hap_ctrl") && *size != expected)
            err = ESP_ERR_INVALID_STATE;
        nvs_close(h);
    }
    // Never let an unreadable existing controller become "unpaired".
    if (err != ESP_OK && err != ESP_ERR_NVS_NOT_FOUND) atomic_store(&failed, true);
    return err == ESP_OK ? 0 : -1;
}

static int change(const char *part, const char *space, const char *key,
                  const uint8_t *val, size_t size)
{
    const char *physical = hap_namespace(part, space);
    if (!physical || !homekit_store_healthy()) return -1;
    xSemaphoreTake(lock, portMAX_DELAY);
    nvs_handle_t h;
    // A reset/OTA fence rejects writes without implying storage damage.
    if (xh_operation() != XH_NORMAL || !homekit_store_healthy()) {
        xSemaphoreGive(lock);
        return -1;
    }
    esp_err_t err = nvs_open(physical, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        if (val) err = nvs_set_blob(h, key, val, size);
        else err = key ? nvs_erase_key(h, key) : nvs_erase_all(h);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    if (err != ESP_OK && err != ESP_ERR_NVS_NOT_FOUND)
        atomic_store(&failed, true);
    xSemaphoreGive(lock);
    return err == ESP_OK ? 0 : -1;
}

int hap_platform_keystore_set(const char *part, const char *space, const char *key,
                              const uint8_t *val, size_t size)
{
    return change(part, space, key, val, size);
}

int hap_platform_keystore_delete(const char *part, const char *space, const char *key)
{
    return change(part, space, key, NULL, 0);
}

int hap_platform_keystore_delete_namespace(const char *part, const char *space)
{
    return change(part, space, NULL, NULL, 0);
}

// Spelling is part of the pinned SDK's platform interface.
int hap_platfrom_keystore_erase_partition(const char *part)
{
    (void)part;
    return -1;
}

esp_err_t homekit_store_unpair(void)
{
    if (xh_operation() != XH_UPDATING) return ESP_ERR_INVALID_STATE;
    xSemaphoreTake(lock, portMAX_DELAY);
    esp_err_t err = settings_clear_namespace(XH_NVS_HAP_CTRL);
    if (err != ESP_OK) atomic_store(&failed, true);
    xSemaphoreGive(lock);
    return err;
}

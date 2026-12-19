#include "settings_store.h"
#include "nvs.h"

static nvs_handle_t storage;
static bool opened;

static esp_err_t remove_key(const char *key)
{
    esp_err_t err = nvs_erase_key(storage, key);
    return err == ESP_ERR_NVS_NOT_FOUND ? ESP_OK : err;
}

static esp_err_t finish_reset(void)
{
    // Keep this allowlist independent of board calibration and OTA metadata.
    // Future BLE code must place application bindings under the reserved key.
    const char *const keys[] = {"network", "lighting", "ble_bonds", "lamp_input", "maintenance"};
    for (unsigned i = 0; i < sizeof(keys)/sizeof(keys[0]); ++i) {
        esp_err_t err = remove_key(keys[i]);
        if (err != ESP_OK) return err;
    }
    esp_err_t err = nvs_commit(storage);
    if (err == ESP_OK) err = remove_key("reset_pending");
    if (err == ESP_OK) err = nvs_commit(storage);
    return err;
}

esp_err_t settings_erase(void)
{
    esp_err_t err = nvs_set_u8(storage, "reset_pending", 1);
    if (err == ESP_OK) err = nvs_commit(storage);
    return err == ESP_OK ? finish_reset() : err;
}

esp_err_t settings_open(preference_t *out, pref_source_t *source)
{
    *out = (preference_t)PREF_DEFAULT;
    *source = PREF_MISSING;
    if (!opened) {
        esp_err_t err = nvs_open("hub", NVS_READWRITE, &storage);
        if (err != ESP_OK) return err;
        opened = true;
    }
    uint8_t pending = 0;
    esp_err_t err = nvs_get_u8(storage, "reset_pending", &pending);
    if (err == ESP_OK) {
        if (pending != 1) return ESP_ERR_INVALID_STATE;
        return finish_reset();
    }
    if (err != ESP_ERR_NVS_NOT_FOUND) return err;
    uint64_t raw = 0;
    err = nvs_get_u64(storage, "lighting", &raw);
    if (err == ESP_ERR_NVS_NOT_FOUND) return ESP_OK;
    // A damaged optional preference must not prevent Wi-Fi maintenance.
    *source = err == ESP_OK && pref_decode(raw, out) ? PREF_VALID : PREF_INVALID;
    return ESP_OK;
}

static esp_err_t write_preference(preference_t value, hub_operation_t owner)
{
    uint64_t raw = pref_encode(value);
    if (!raw || hub_operation() != owner) return ESP_ERR_INVALID_STATE;
    esp_err_t err = nvs_set_u64(storage, "lighting", raw);
    if (err == ESP_ERR_NVS_TYPE_MISMATCH) {
        err = remove_key("lighting");
        if (err == ESP_OK) err = nvs_set_u64(storage, "lighting", raw);
    }
    return err == ESP_OK ? nvs_commit(storage) : err;
}

esp_err_t settings_write(preference_t value)
{
    return write_preference(value, HUB_NORMAL);
}

esp_err_t settings_write_ota(preference_t value)
{
    return write_preference(value, HUB_UPDATING);
}

lamp_input_t settings_read_lamp_input(void)
{
    uint64_t raw = 0;
    if (nvs_get_u64(storage, "lamp_input", &raw) != ESP_OK) return (lamp_input_t){0};
    lamp_input_t input = {.full_mw = raw >> 32, .idle_mw = (uint32_t)raw};
    return lamp_input_valid(input) ? input : (lamp_input_t){0};
}

esp_err_t settings_write_lamp_input(lamp_input_t input)
{
    if (!lamp_input_valid(input)) return ESP_ERR_INVALID_ARG;
    if (hub_operation() != HUB_NORMAL) return ESP_ERR_INVALID_STATE;
    uint64_t raw = ((uint64_t)input.full_mw << 32) | input.idle_mw;
    esp_err_t err = nvs_set_u64(storage, "lamp_input", raw);
    if (err == ESP_ERR_NVS_TYPE_MISMATCH) {
        err = remove_key("lamp_input");
        if (err == ESP_OK) err = nvs_set_u64(storage, "lamp_input", raw);
    }
    return err == ESP_OK ? nvs_commit(storage) : err;
}

// Called with the network mutex held, including the final admission check.
// network_forget() takes the same mutex before the reset worker erases keys.
esp_err_t settings_network_commit(nvs_handle_t net, const void *candidate, size_t size)
{
    if (hub_operation() != HUB_SWITCHING) return ESP_ERR_INVALID_STATE;
    esp_err_t err = nvs_set_blob(net, "network", candidate, size);
    return err == ESP_OK ? nvs_commit(net) : err;
}

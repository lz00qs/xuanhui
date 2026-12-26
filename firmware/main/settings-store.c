#include "identity.h"
#include "settings-store.h"
#include "nvs.h"

static nvs_handle_t storage;
static bool opened;

static esp_err_t open_storage(void)
{
    if (opened) return ESP_OK;
    esp_err_t err = nvs_open(XH_NVS, NVS_READWRITE, &storage);
    opened = err == ESP_OK;
    return err;
}

static esp_err_t remove_key(const char *key)
{
    esp_err_t err = nvs_erase_key(storage, key);
    return err == ESP_ERR_NVS_NOT_FOUND ? ESP_OK : err;
}

esp_err_t settings_clear_namespace(const char *space)
{
    nvs_handle_t h;
    esp_err_t err = nvs_open(space, NVS_READONLY, &h);
    if (err == ESP_ERR_NVS_NOT_FOUND) return ESP_OK;
    if (err != ESP_OK) return err;
    nvs_close(h);
    err = nvs_open(space, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_erase_all(h);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    return err;
}

static esp_err_t finish_reset(void)
{
    // Keep this allowlist independent of board calibration and OTA metadata.
    // Keep clearing the reserved application key as well as the NimBLE store.
    const char *const keys[] = {"xh_network", "xh_lighting", "xh_ble_bonds", "xh_lamp_input",
                                "xh_maintenance", "xh_access", XH_NVS_DEVICE_NAME};
    for (unsigned i = 0; i < sizeof(keys)/sizeof(keys[0]); ++i) {
        esp_err_t err = remove_key(keys[i]);
        if (err != ESP_OK) return err;
    }
    esp_err_t err = nvs_commit(storage);
    // All variants must finish an interrupted reset, including after rollback.
    if (err == ESP_OK) err = settings_clear_namespace(XH_NVS_BLE_PEERS);
    if (err == ESP_OK) err = settings_clear_namespace(XH_NVS_BLE);
    if (err == ESP_OK) err = settings_clear_namespace(XH_NVS_HAP_CTRL);
    if (err == ESP_OK) err = settings_clear_namespace(XH_NVS_HAP_MAIN);
    if (err == ESP_OK) err = settings_clear_namespace(XH_NVS_HOMEKIT);
    if (err == ESP_OK) err = remove_key("xh_reset");
    if (err == ESP_OK) err = nvs_commit(storage);
    return err;
}

esp_err_t settings_erase(void)
{
    // Boot recovery can be requested before the first successful open.
    // Never clear even one key until the reset marker has been committed.
    esp_err_t err = open_storage();
    if (err == ESP_OK) err = nvs_set_u8(storage, "xh_reset", 1);
    if (err == ESP_OK) err = nvs_commit(storage);
    return err == ESP_OK ? finish_reset() : err;
}

esp_err_t settings_open(preference_t *out, pref_source_t *source)
{
    *out = (preference_t)XH_PREF_DEFAULT;
    *source = PREF_MISSING;
    esp_err_t err = open_storage();
    if (err != ESP_OK) return err;
    uint8_t pending = 0;
    err = nvs_get_u8(storage, "xh_reset", &pending);
    if (err == ESP_OK) {
        if (pending != 1) return ESP_ERR_INVALID_STATE;
        return finish_reset();
    }
    if (err != ESP_ERR_NVS_NOT_FOUND) return err;
    uint64_t raw = 0;
    err = nvs_get_u64(storage, "xh_lighting", &raw);
    if (err == ESP_ERR_NVS_NOT_FOUND) return ESP_OK;
    // A damaged optional preference must not prevent Wi-Fi maintenance.
    *source = err == ESP_OK && pref_decode(raw, out) ? PREF_VALID : PREF_INVALID;
    return ESP_OK;
}

static esp_err_t write_preference(preference_t value, xh_operation_t owner)
{
    uint64_t raw = pref_encode(value);
    if (!raw || xh_operation() != owner) return ESP_ERR_INVALID_STATE;
    esp_err_t err = nvs_set_u64(storage, "xh_lighting", raw);
    if (err == ESP_ERR_NVS_TYPE_MISMATCH) {
        err = remove_key("xh_lighting");
        if (err == ESP_OK) err = nvs_set_u64(storage, "xh_lighting", raw);
    }
    return err == ESP_OK ? nvs_commit(storage) : err;
}

esp_err_t settings_write(preference_t value)
{
    return write_preference(value, XH_NORMAL);
}

esp_err_t settings_write_ota(preference_t value)
{
    return write_preference(value, XH_UPDATING);
}

// Keep watts and both endpoints in a single NVS write. Default limits use
// the original full:32 / idle:32 encoding, including after reverting a range.
// Custom, low to high: idle:20 full:20 min:7 max:7 tag:2 CRC-8:8. The tag
// makes old firmware reject the record as an out-of-range full_mw.
_Static_assert(LAMP_INPUT_MAX_MW < (1U << 20), "lamp power must fit in 20 bits");
#define XH_LAMP_RANGE_TAG (UINT64_C(3) << 54)

static uint64_t lamp_encode(lamp_input_t input)
{
    input = lamp_input_defaults(input);
    if (input.min_pct == 1 && input.max_pct == 100)
        return ((uint64_t)input.full_mw << 32) | input.idle_mw;
    uint64_t raw = XH_LAMP_RANGE_TAG | ((uint64_t)input.max_pct << 47) |
                   ((uint64_t)input.min_pct << 40) | ((uint64_t)input.full_mw << 20) |
                   input.idle_mw;
    uint8_t crc = 0;
    for (unsigned i = 0; i < 56; i += 8) {
        crc ^= (uint8_t)(raw >> i);
        for (int bit = 0; bit < 8; ++bit)
            crc = (crc << 1) ^ ((crc & 0x80) ? 0x07 : 0);
    }
    return raw | ((uint64_t)crc << 56);
}

lamp_input_t settings_read_lamp_input(void)
{
    const lamp_input_t unset = {.min_pct = 1, .max_pct = 100};
    uint64_t raw = 0;
    if (nvs_get_u64(storage, "xh_lamp_input", &raw) != ESP_OK) return unset;
    lamp_input_t input = {.full_mw = raw >> 32, .idle_mw = (uint32_t)raw};
    if ((raw & XH_LAMP_RANGE_TAG) == XH_LAMP_RANGE_TAG) {
        input = (lamp_input_t){
            .idle_mw = raw & 0xfffff, .full_mw = (raw >> 20) & 0xfffff,
            .min_pct = (raw >> 40) & 0x7f, .max_pct = (raw >> 47) & 0x7f,
        };
    }
    if (!lamp_input_valid(input) || lamp_encode(input) != raw) return unset;
    return lamp_input_defaults(input);
}

esp_err_t settings_write_lamp_input(lamp_input_t input)
{
    if (!lamp_input_valid(input)) return ESP_ERR_INVALID_ARG;
    if (xh_operation() != XH_NORMAL) return ESP_ERR_INVALID_STATE;
    uint64_t raw = lamp_encode(input);
    esp_err_t err = nvs_set_u64(storage, "xh_lamp_input", raw);
    if (err == ESP_ERR_NVS_TYPE_MISMATCH) {
        err = remove_key("xh_lamp_input");
        if (err == ESP_OK) err = nvs_set_u64(storage, "xh_lamp_input", raw);
    }
    return err == ESP_OK ? nvs_commit(storage) : err;
}

// Called with the network mutex held, including the final admission check.
// network_forget() takes the same mutex before the reset worker erases keys.
esp_err_t settings_network_commit(nvs_handle_t net, const void *candidate, size_t size)
{
    if (xh_operation() != XH_SWITCHING) return ESP_ERR_INVALID_STATE;
    esp_err_t err = nvs_set_blob(net, "xh_network", candidate, size);
    return err == ESP_OK ? nvs_commit(net) : err;
}

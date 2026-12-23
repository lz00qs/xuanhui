#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "homekit-store.h"
#include "settings-store.h"
#include "hap_platform_keystore.h"

enum { SETUP = 1, ACCESSORY, CONTROLLER };
static struct {
    uint8_t data[64];
    size_t size;
} namespaces[4];
static uint8_t enabled, language;
static bool have_enabled, have_language, deny;
static unsigned calls;
static xh_operation_t owner;

xh_operation_t xh_operation(void) { return owner; }
uint32_t esp_random(void) { return 28751391 + 135447 * ++calls; }

esp_err_t nvs_open(const char *space, int mode, nvs_handle_t *h)
{
    assert(mode == NVS_READONLY || mode == NVS_READWRITE);
    if (deny) return ESP_FAIL;
    if (!strcmp(space, "xh_homekit")) *h = SETUP;
    else if (!strcmp(space, "xh_hap_main")) *h = ACCESSORY;
    else if (!strcmp(space, "xh_hap_ctrl")) *h = CONTROLLER;
    else assert(0);
    return ESP_OK;
}

void nvs_close(nvs_handle_t h) { assert(h > 0 && h <= CONTROLLER); }
esp_err_t nvs_commit(nvs_handle_t h) { nvs_close(h); return ESP_OK; }

esp_err_t nvs_get_u8(nvs_handle_t h, const char *key, uint8_t *v)
{
    assert(h == SETUP);
    if (!strcmp(key, "xh_language")) {
        if (!have_language) return ESP_ERR_NVS_NOT_FOUND;
        *v = language;
        return ESP_OK;
    }
    assert(!strcmp(key, "xh_enabled"));
    if (!have_enabled) return ESP_ERR_NVS_NOT_FOUND;
    *v = enabled;
    return ESP_OK;
}

esp_err_t nvs_set_u8(nvs_handle_t h, const char *key, uint8_t v)
{
    assert(h == SETUP);
    if (!strcmp(key, "xh_language")) {
        assert(owner == XH_UPDATING && v <= 1);
        language = v;
        have_language = true;
        return ESP_OK;
    }
    assert(!strcmp(key, "xh_enabled"));
    enabled = v;
    have_enabled = true;
    return ESP_OK;
}

esp_err_t nvs_get_blob(nvs_handle_t h, const char *key, void *v, size_t *n)
{
    if (h == SETUP) assert(!strcmp(key, "xh_setup_v1"));
    if (!namespaces[h].size) return ESP_ERR_NVS_NOT_FOUND;
    assert(key && *n >= namespaces[h].size);
    *n = namespaces[h].size;
    memcpy(v, namespaces[h].data, *n);
    return ESP_OK;
}

esp_err_t nvs_set_blob(nvs_handle_t h, const char *key, const void *v, size_t n)
{
    if (h == SETUP) assert(!strcmp(key, "xh_setup_v1"));
    assert(key && n <= sizeof(namespaces[h].data));
    memcpy(namespaces[h].data, v, n);
    namespaces[h].size = n;
    return ESP_OK;
}

esp_err_t nvs_erase_all(nvs_handle_t h)
{
    namespaces[h].size = 0;
    return ESP_OK;
}
esp_err_t nvs_erase_key(nvs_handle_t h, const char *key)
{
    assert(key);
    return nvs_erase_all(h);
}

esp_err_t settings_clear_namespace(const char *space)
{
    assert(!strcmp(space, "xh_hap_ctrl"));
    return nvs_erase_all(CONTROLLER);
}

int main(int argc, char **argv)
{
    homekit_setup_t original, again;
    bool on = false;
    assert(!homekit_store_english());
    assert(homekit_store_init(&on) == ESP_OK && on);
    assert(homekit_store_setup(&original) == ESP_OK && homekit_valid(&original));
    unsigned count = calls;
    assert(homekit_store_enable(false) == ESP_OK);
    assert(homekit_store_init(&on) == ESP_OK && !on);
    assert(homekit_store_enable(true) == ESP_OK);
    assert(homekit_store_setup(&again) == ESP_OK && !memcmp(&original,&again,sizeof(again)));
    assert(calls == count);
    uint8_t value = 77;
    assert(!hap_platform_keystore_set("nvs", "hap_main", "acc_id", &value, 1));
    assert(!hap_platform_keystore_set("nvs", "hap_ctrl", "0", &value, 1));
    assert(homekit_store_language(true) != ESP_OK && !have_language);
    for (int english = 1; english >= 0; --english) {
        owner = XH_UPDATING;
        assert(homekit_store_language(english) == ESP_OK);
        assert(homekit_store_enable(false) != ESP_OK);
        owner = XH_NORMAL;
        assert(homekit_store_english() == english);
        assert(homekit_store_init(&on) == ESP_OK && on);
        assert(homekit_store_setup(&again) == ESP_OK && !memcmp(&original, &again, sizeof(again)));
        assert(calls == count);
        assert(namespaces[ACCESSORY].size == 1 && namespaces[ACCESSORY].data[0] == value);
        assert(namespaces[CONTROLLER].size == 1 && namespaces[CONTROLLER].data[0] == value);
    }
    language = 2;
    assert(!homekit_store_english());
    owner = XH_UPDATING;
    deny = true;
    assert(homekit_store_language(true) != ESP_OK && !homekit_store_english());
    deny = false;
    assert(homekit_store_language(true) == ESP_OK);
    owner = XH_NORMAL;
    puts("PASS Chinese default, both languages after simulated reboot, setup and pairing retained");
    assert(hap_platfrom_keystore_erase_partition("nvs"));
    assert(hap_platform_keystore_delete_namespace("nvs","xuanhui"));
    assert(hap_platform_keystore_delete_namespace("nvs","xh_homekit"));
    assert(hap_platform_keystore_delete_namespace("nvs","xh_hap_ctrl"));
    assert(hap_platform_keystore_delete_namespace("nvs","xh_hap_main"));
    assert(hap_platform_keystore_delete_namespace("unused","hap_ctrl"));
    size_t n = 1;
    uint8_t actual = 0;
    assert(!hap_platform_keystore_get("nvs", "hap_main", "acc_id", &actual, &n) && actual == value);
    assert(!hap_platform_keystore_get("nvs", "hap_ctrl", "0", &actual, &n) && actual == value);
    assert(homekit_store_unpair() != ESP_OK);
    owner = XH_UPDATING;
    assert(hap_platform_keystore_delete("nvs", "hap_ctrl", "0"));
    assert(namespaces[CONTROLLER].size && homekit_store_healthy());
    assert(homekit_store_unpair() == ESP_OK && !namespaces[CONTROLLER].size);
    assert(homekit_store_english());
    assert(namespaces[ACCESSORY].size && namespaces[SETUP].size);
    owner = XH_RESETTING;
    homekit_store_drain();
    assert(homekit_store_language(false) != ESP_OK && homekit_store_english());
    assert(homekit_store_enable(true) != ESP_OK && homekit_store_setup(&again) != ESP_OK);
    assert(hap_platform_keystore_set("nvs", "hap_ctrl", "0", &value, 1));
    owner = XH_NORMAL;
    namespaces[SETUP].data[3] = '?';
    assert(homekit_store_setup(&again) == ESP_ERR_INVALID_STATE && calls == count);
    deny = true;
    assert(homekit_store_init(&on) != ESP_OK);
    if (argc == 2 && !strcmp(argv[1], "write")) {
        assert(hap_platform_keystore_set("nvs", "hap_ctrl", "0", &value, 1));
    } else {
        size_t size = 1;
        assert(hap_platform_keystore_get("nvs", "hap_ctrl", "0", &value, &size));
    }
    assert(!homekit_store_healthy() && namespaces[ACCESSORY].size);
    puts("PASS migration, setup reuse, disable/reboot, scoped unpair, SW1 fence and NVS failure");
}

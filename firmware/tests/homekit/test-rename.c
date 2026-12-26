// Exercise the SDK's Name storage and actual Bonjour TXT records with one
// paired controller, a live session and simulated keystore/mDNS failures.
#include <assert.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <json_generator.h>

enum { HAP_SUCCESS = 0, HAP_FAIL = -1, HAP_MAX_SESSIONS = 1,
       HAP_FF_HARDWARE_AUTH = 1, HAP_FF_SW_TOKEN_AUTH = 2,
       HAP_SF_ACC_UNPAIRED = 1, HAP_SF_ACC_UNCONFIGURED = 2 };
typedef struct { const char *key, *value; } mdns_txt_item_t;
typedef struct { struct { char *s; } val; } __hap_char_t;
typedef int hap_serv_t;
typedef int SemaphoreHandle_t;
static bool locked;
static hap_serv_t info_service;
static __hap_char_t name_char;
static struct {
    struct { char *name, *model; } primary_acc;
    uint32_t config_num;
    unsigned features, state_num, cid;
    int hap_mdns_handle, controllers[1], sessions[1];
    char acc_id[18], setup_hash_str[9];
} hap_priv = { .config_num = 65534, .state_num = 9, .controllers = {7}, .sessions = {3},
               .acc_id = "12:34:56:78:90:AB", .setup_hash_str = "abcd" };

#define HAP_KEYSTORE_NAMESPACE_HAPMAIN "hap_main"
#define HAP_KEY_CONFIG_NUM "config_num"
#define ESP_MFI_DEBUG(...) ((void)0)
#define xSemaphoreTake(lock, timeout) do { assert(lock && !locked); locked = true; } while (0)
#define xSemaphoreGive(lock) do { assert(lock && locked); locked = false; } while (0)
#define hap_acc_get_serv_by_uuid(...) (&info_service)
#define hap_serv_get_char_by_uuid(service, uuid) ((service) == &info_service ? &name_char : NULL)
#define hap_platform_memory_free free
#define hap_platform_httpd_get_port() 5556
#define hap_is_network_configured() true
#define is_accessory_paired() (hap_priv.controllers[0] == 7)
#define hap_increment_and_save_state_num() (++hap_priv.state_num)
#define hap_increment_and_save_config_num() (++hap_priv.config_num)

static char stored[65], instance[64];
static uint32_t saved_config = 65534, advertised;
static unsigned writes, renames, updates;
static bool fail_store, fail_instance, fail_txt;

static int hap_keystore_get(const char *space, const char *key, uint8_t *buf, size_t *len)
{
    assert(!strcmp(space, "hap_main") && !strcmp(key, "xh_name"));
    if (!*stored) return HAP_FAIL;
    assert(*len >= strlen(stored));
    *len = strlen(stored);
    memcpy(buf, stored, *len);
    return HAP_SUCCESS;
}

static int hap_keystore_set(const char *space, const char *key, const uint8_t *buf, size_t len)
{
    assert(!strcmp(space, "hap_main")); // No pairing or identity writes.
    if (!strcmp(key, "config_num")) {
        assert(len == sizeof(saved_config));
        memcpy(&saved_config, buf, len);
    } else {
        assert(!strcmp(key, "xh_name") && len < sizeof(stored));
        if (fail_store) return HAP_FAIL;
        memcpy(stored, buf, len);
        stored[len] = 0;
    }
    ++writes;
    return HAP_SUCCESS;
}

static int hap_mdns_serv_update_txt(int *handle, mdns_txt_item_t *txt, int count)
{
    assert(locked && handle == &hap_priv.hap_mdns_handle && *instance);
    ++updates;
    if (fail_txt) return HAP_FAIL;
    bool identity = false, paired = false;
    advertised = 0;
    for (int i = 0; i < count; ++i) {
        if (!strcmp(txt[i].key, "c#")) advertised = atoi(txt[i].value);
        if (!strcmp(txt[i].key, "id")) identity = !strcmp(txt[i].value, "12:34:56:78:90:AB");
        if (!strcmp(txt[i].key, "sf")) paired = !strcmp(txt[i].value, "0");
    }
    assert(identity && paired && advertised == saved_config);
    return HAP_SUCCESS;
}

static int hap_mdns_serv_start(int *h, const char *name, const char *type, const char *proto,
                               int port, mdns_txt_item_t *txt, int count)
{
    assert(!*instance && !strcmp(type, "_hap") && !strcmp(proto, "_tcp") && port == 5556);
    strcpy(instance, name);
    return hap_mdns_serv_update_txt(h, txt, count);
}

static int hap_mdns_serv_name_change(int *h, const char *name)
{
    assert(locked && h == &hap_priv.hap_mdns_handle && *instance);
    ++renames;
    if (fail_instance) return HAP_FAIL;
    strcpy(instance, name);
    return HAP_SUCCESS;
}

static int hap_mdns_serv_stop(int *h)
{
    assert(locked && h == &hap_priv.hap_mdns_handle && *instance);
    instance[0] = 0;
    return HAP_SUCCESS;
}

#include <xh-rename.h>

static void check(const char *name, uint32_t config)
{
    assert(!locked && is_accessory_paired() && hap_xh_sessions() == 1 && hap_priv.sessions[0] == 3);
    assert(name_char.val.s == hap_priv.primary_acc.name && !strcmp(name_char.val.s, name));
    assert(!strcmp(stored, name) && hap_priv.config_num == config);
    assert(!strcmp(instance, name) && advertised == config);
}

int main(void)
{
    const char *a = "玄晖 B9F8", *b = "桌灯 \"A\" B9F8";
    mdns_lock = 1;
    name_char.val.s = hap_priv.primary_acc.name = strdup(a);
    assert(!hap_xh_save_name(a) && !hap_mdns_announce(false));
    assert(!hap_xh_rename(a) && writes == 1 && !renames && updates == 1);
    assert(hap_xh_rename("") && hap_xh_rename("\xff"));
    fail_store = true;
    assert(hap_xh_rename(b)); // c# written, name commit interrupted.
    check(a, 65534);
    fail_store = false;
    fail_instance = true;
    assert(hap_xh_rename(b) && renames == 1 && updates == 1);
    fail_instance = false;
    fail_txt = true;
    assert(hap_xh_rename(b) && hap_xh_rename(b));
    fail_txt = false;
    assert(!hap_xh_rename(b) && !hap_xh_save_name(b)); // Boot marker agrees.
    assert(renames == 2 && updates == 4 && writes == 4 && hap_priv.state_num == 10);
    check(b, 65535);

    assert(!hap_xh_publish(false) && !hap_xh_rename(a));
    assert(!*instance && renames == 2 && updates == 4);
    assert(!hap_xh_publish(true));
    check(a, 1);
    free(name_char.val.s);
    puts("PASS HAP live rename, retry, offline publish, c# wrap and pairing identity");
}

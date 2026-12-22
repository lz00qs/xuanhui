// Use the pinned SDK's controller table, TLV parser and /pairings handler.
// Only storage, event delivery and session teardown are simulated.
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <esp_hap_pair_common.h>
#include <esp_hap_keystore.h>

enum { HAP_SUCCESS = 0, HAP_FAIL = -1 };
static struct { hap_ctrl_data_t controllers[HAP_MAX_CONTROLLERS]; } hap_priv;
static bool deny_write;
static int deny_delete = -1;
static unsigned closed, unpaired;

#define ESP_MFI_DEBUG(...) ((void)0)
#define hap_report_event(...) ((void)0)
#define hap_send_event(...) (++unpaired)
#define hap_start_pairing_mode_timer() ((void)0)

int hap_keystore_get(const char *space, const char *key, uint8_t *val, size_t *len)
{
    return HAP_FAIL;
}

int hap_keystore_set(const char *space, const char *key, const uint8_t *val, size_t len)
{
    assert(!strcmp(space, "hap_ctrl") && len == sizeof(hap_ctrl_info_t));
    return deny_write ? HAP_FAIL : HAP_SUCCESS;
}

int hap_keystore_delete_namespace(const char *space)
{
    assert(0);
    return HAP_FAIL;
}

int hap_keystore_delete(const char *space, const char *key)
{
    assert(!strcmp(space, "hap_ctrl") && strlen(key) == 1);
    return *key - '0' == deny_delete ? HAP_FAIL : HAP_SUCCESS;
}

void hap_close_sessions_of_ctrl(hap_ctrl_data_t *ctrl)
{
    assert(ctrl && ctrl->valid);
    ++closed;
}

#include <esp_hap_pair_common.c>
#include <esp_hap_controllers.c>
#include <esp_hap_pairings.c>

static void request(uint8_t method, char *id, uint8_t perms, int expected)
{
    hap_secure_session_t session = {.state = STATE_VERIFIED, .ctrl = hap_get_controller("admin")};
    uint8_t buf[128], key[ED_KEY_LEN] = {0}, state = STATE_M1, error = 0;
    hap_tlv_data_t data;
    hap_tlv_data_init(&data, buf, sizeof(buf));
    assert(add_tlv(&data, kTLVType_State, 1, &state) > 0);
    assert(add_tlv(&data, kTLVType_Method, 1, &method) > 0);
    assert(add_tlv(&data, kTLVType_Identifier, strlen(id), id) > 0);
    if (method == HAP_METHOD_ADD_PAIRING) {
        assert(add_tlv(&data, kTLVType_PublicKey, sizeof(key), key) > 0);
        assert(add_tlv(&data, kTLVType_Permissions, 1, &perms) > 0);
    }
    int n = 0;
    assert(hap_pairings_process(&session, buf, data.curlen, sizeof(buf), &n) == expected);
    assert(get_value_from_tlv(buf, n, kTLVType_State, &state, 1) == 1 && state == STATE_M2);
    int len = get_value_from_tlv(buf, n, kTLVType_Error, &error, 1);
    assert(expected == HAP_SUCCESS ? len < 0 : len == 1 && error == kTLVError_Unknown);
}

int main(void)
{
    hap_ctrl_data_t *admin = hap_controller_get_empty_loc();
    strcpy(admin->info.id, "admin");
    admin->info.perms = 1;
    assert(hap_controller_save(admin) == HAP_SUCCESS);
    deny_write = true;
    request(HAP_METHOD_ADD_PAIRING, "guest", 0, HAP_FAIL);
    assert(hap_get_paired_controller_count() == 1);
    deny_write = false;
    request(HAP_METHOD_ADD_PAIRING, "guest", 0, HAP_SUCCESS);
    deny_write = true;
    request(HAP_METHOD_ADD_PAIRING, "guest", 1, HAP_FAIL);
    assert(!hap_get_controller("guest")->info.perms);
    deny_delete = 1;
    request(HAP_METHOD_REMOVE_PAIRING, "admin", 0, HAP_FAIL);
    assert(!closed && !unpaired && hap_get_paired_controller_count() == 2);
    deny_delete = 0;
    request(HAP_METHOD_REMOVE_PAIRING, "admin", 0, HAP_FAIL);
    assert(closed == 1 && !unpaired && is_admin_paired());
    deny_delete = -1;
    request(HAP_METHOD_REMOVE_PAIRING, "admin", 0, HAP_SUCCESS);
    assert(closed == 2 && unpaired == 1 && !is_accessory_paired());

    // Removing one of two admins must leave all other bindings intact.
    deny_write = false;
    strcpy(admin->info.id, "admin");
    admin->info.perms = 1;
    assert(hap_controller_save(admin) == HAP_SUCCESS);
    request(HAP_METHOD_ADD_PAIRING, "guest", 0, HAP_SUCCESS);
    request(HAP_METHOD_ADD_PAIRING, "second", 1, HAP_SUCCESS);
    request(HAP_METHOD_REMOVE_PAIRING, "second", 0, HAP_SUCCESS);
    assert(closed == 3 && unpaired == 1 && hap_get_paired_controller_count() == 2);
    assert(hap_get_controller("guest") && is_admin_paired());
    puts("PASS SDK pairing write failures, permission rollback, last admin and retry");
}

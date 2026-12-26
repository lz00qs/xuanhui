#include "ble-control.h"

#include <stdatomic.h>
#include <string.h>
#include "ble-protocol.h"
#include "ble-ota.h"
#include "ble-management.h"
#include "xuanhui-hub.h"
#include "identity.h"
#include "display-name.h"
#include "power.h"
#include "esp_app_desc.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "nvs.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "host/ble_hs.h"
#include "host/ble_store.h"
#include "nimble/nimble_port.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

#if !defined(CONFIG_BT_NIMBLE_SM_SC) || CONFIG_BT_NIMBLE_SM_SC_ONLY || \
    !defined(CONFIG_BT_NIMBLE_NVS_PERSIST) || !defined(CONFIG_ESP_COEX_SW_COEXIST_ENABLE) || \
    defined(CONFIG_BT_NIMBLE_SM_LEGACY) || defined(CONFIG_BT_NIMBLE_SM_SC_DEBUG_KEYS) || \
    defined(CONFIG_BT_NIMBLE_HANDLE_REPEAT_PAIRING_DELETION)
#error "Light control requires SC without legacy pairing, persistent bonds and Wi-Fi coexistence"
#endif
_Static_assert(CONFIG_BT_NIMBLE_MAX_CONNECTIONS == 2 && CONFIG_BT_CTRL_BLE_MAX_ACT >= 3,
               "Two connections plus an advertising activity");
_Static_assert(MYNEWT_VAL(BLE_SM_MAX_PROCS) >= CONFIG_BT_NIMBLE_MAX_CONNECTIONS,
               "Both centrals must be able to restore encryption concurrently");
_Static_assert(2 * CONFIG_BT_NIMBLE_MAX_BONDS == XH_BLE_PEER_LIMIT, "Keep the console bond limit in sync");
_Static_assert(XH_BLE_NAME_MAX + 2 <= BLE_HS_ADV_MAX_SZ &&
               XH_BLE_NAME_MAX <= MYNEWT_VAL(BLE_SVC_GAP_DEVICE_NAME_MAX_LENGTH),
               "The complete GAP name must fit in one scan response");

#define TAG "xh_ble"
#define XH_UUID(id) BLE_UUID128_INIT(0x0f, 0x55, 0x11, 0x22, 0x9a, 0x71, 0xc3, 0xb0, \
                                    0x70, 0x4c, 0x8b, 0xa1, id, 0x01, 0xe7, 0x45)
static const ble_uuid128_t service_uuid = XH_UUID(1), identity_uuid = XH_UUID(2),
                           control_uuid = XH_UUID(3), state_uuid = XH_UUID(4),
                           ota_uuid = XH_UUID(5), data_uuid = XH_UUID(6), version_uuid = XH_UUID(7),
                           management_uuid = XH_UUID(8), pairing_uuid = XH_UUID(9);
static const char identity[] = XH_MODEL "/1";

typedef struct {
    uint16_t handle;
    bool used, subscribed, secure, closing, has_baseline, known;
    int64_t deadline;
    uint64_t sent;
    uint64_t scope;
    xh_management_t *management;
    bool terminating;
    int64_t management_until;
} link_t;

// Only the NimBLE host accesses GAP, the selected link and the light snapshot.
static link_t links[CONFIG_BT_NIMBLE_MAX_CONNECTIONS];
static uint64_t last_scope; // Keep advancing across NimBLE resets and reused handles.
static light_view_t view;
static uint16_t state_handle;
static uint8_t address_type;
static bool ready, advertising, reset_pending, incomplete_bonds;
static unsigned bonds;
static link_t *pairing;
static uint32_t request_id;
static bool approved;
static struct ble_npl_event update_event, command_event;
static struct ble_npl_callout timer;
static portMUX_TYPE status_lock = portMUX_INITIALIZER_UNLOCKED;
// The host builds the full snapshot off-stack. Readers only copy the published view.
static xh_ble_status_t snapshot, published;
static ble_store_write_fn *store_write;
static ble_store_delete_fn *store_delete;
static bool saving_pair, attempted, saved_our, saved_peer, delete_failed, storage_uncertain;
static ble_addr_t new_identity;
static StaticSemaphore_t store_buf;
static SemaphoreHandle_t store_lock;
enum { COLD, STARTING, RUNNING, RETRY, UNAVAILABLE };
enum { CLEAR_IDLE, CLEAR_RESERVED, CLEAR_ADMIN, CLEAR_LOCAL, CLEAR_ONE, CLEAR_RUNNING, CLEAR_CANCELLED, CLEAR_DONE };
static atomic_int startup, clear_command;
static char clear_id[XH_BLE_PEER_ID_SIZE];
static atomic_bool timer_failed;
static bool empty_before_start;
static esp_err_t result;

void ble_store_config_init(void);
static void on_sync(void);

static link_t *lookup(uint16_t handle)
{
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i)
        if (links[i].used && links[i].handle == handle) return &links[i];
    return NULL;
}

// Closing links still occupy controller slots until DISCONNECT (or CONNECT failure).
static unsigned connected(void)
{
    unsigned count = 0;
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) count += links[i].used;
    return count;
}

static void discard_management(link_t *link)
{
    management_release(link->management);
    link->management = NULL;
}

static void retire_management(link_t *link)
{
    // Detach before taking the session lock so a pending login cannot
    // recreate this link's sessions after the purge.
    discard_management(link);
    if (link->scope) web_forget_ble_sessions(link->scope);
    link->scope = 0;
}

static void revoke_link(link_t *link)
{
    if (link->closing) return;
    link->secure = false;
    link->closing = true;
    // The old admission deadline is no longer needed. A queued HCI command
    // is not proof of disconnection, even if the controller accepted it.
    link->deadline = esp_timer_get_time() + 5000000;
    retire_management(link);
}

static void close_link(link_t *link)
{
    if (link->terminating) return;
    revoke_link(link);
    int rc = ble_gap_terminate(link->handle, BLE_ERR_REM_USER_CONN_TERM);
    link->terminating = !rc || rc == BLE_HS_EALREADY;
}

static void finish_pair(bool success)
{
    // IDF 6.1 rejects inbound Pairing Requests at level 1, but still
    // restores encryption from an existing LTK. Level 2 is only temporary.
    ble_hs_cfg.sm_sec_lvl = 1;
    // NimBLE may update RAM even if an NVS write fails. Roll back only
    // the fresh identity checked before the first half of this bond.
    if (!success && attempted) ble_store_util_delete_peer(&new_identity);
    if (request_id) network_pair_finish(request_id, success);
    request_id = 0;
    pairing = NULL;
    approved = false;
    saving_pair = attempted = saved_our = saved_peer = false;
}

static void cancel_pair(void)
{
    if (pairing) close_link(pairing);
    finish_pair(false);
}

static bool approval_valid(void)
{
    return ready && approved && pairing && !pairing->closing && esp_timer_get_time() < pairing->deadline &&
           network_ble_enabled() && xh_operation() == XH_NORMAL && network_pair_result(request_id) == 1;
}

static const char hex_digits[] = "0123456789abcdef";

static void peer_id(char id[XH_BLE_PEER_ID_SIZE], const ble_addr_t *addr)
{
    id[0] = '0' + addr->type;
    id[1] = '-';
    for (unsigned i = 0; i < 6; ++i) {
        uint8_t byte = addr->val[5 - i];
        id[2 + 2 * i] = hex_digits[byte >> 4];
        id[3 + 2 * i] = hex_digits[byte & 15];
    }
    id[XH_BLE_PEER_ID_SIZE - 1] = 0;
}

bool xh_ble_peer_id_valid(const char *id)
{
    return id && id[0] >= '0' && id[0] <= '3' && id[1] == '-' &&
           strspn(id + 2, hex_digits) == 12 && !id[14] && strcmp(id, "0-000000000000");
}

static int peer_index(const xh_ble_status_t *s, const char *id)
{
    for (unsigned i = 0; i < s->peer_count; ++i)
        if (!strcmp(id, s->peers[i].id)) return (int)i;
    return -1;
}

static bool bonds_uncertain(void) { return incomplete_bonds || storage_uncertain; }

static void publish(void)
{
    int64_t left = network_pair_deadline() - esp_timer_get_time();
    snapshot.available = ready;
    snapshot.bonds = bonds;
    snapshot.incomplete_bonds = bonds_uncertain();
    snapshot.remaining_s = left > 0 ? (left + 999999) / 1000000 : 0;
    snapshot.stack_free = uxTaskGetStackHighWaterMark(NULL);
    snapshot.connections = snapshot.authenticated = 0;
    if (!ready || storage_uncertain) snapshot.peer_count = 0;
    for (unsigned i = 0; i < snapshot.peer_count; ++i) snapshot.peers[i].connected = false;
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; i++) {
        if (!links[i].used || links[i].closing) continue;
        ++snapshot.connections;
        snapshot.authenticated += links[i].secure;
        struct ble_gap_conn_desc desc;
        if (!snapshot.peer_count || !links[i].secure || ble_gap_conn_find(links[i].handle, &desc)) continue;
        char id[XH_BLE_PEER_ID_SIZE];
        peer_id(id, &desc.peer_id_addr);
        int idx = peer_index(&snapshot, id);
        if (idx >= 0) snapshot.peers[idx].connected = true;
    }
    portENTER_CRITICAL(&status_lock);
    published = snapshot;
    portEXIT_CRITICAL(&status_lock);
}

static void recover_host(int reason)
{
    if (reset_pending) return;
    reset_pending = true;
    ready = false;
    publish();
    // Keep the slots until NimBLE actually tears down the controller links.
    // In IDF 6.1 another terminate after TERM_FAILURE can return EALREADY.
    ble_hs_sched_reset(reason);
}

void xh_ble_status(xh_ble_status_t *out)
{
    portENTER_CRITICAL(&status_lock);
    *out = published;
    out->busy = atomic_load(&clear_command) != CLEAR_IDLE;
    portEXIT_CRITICAL(&status_lock);
}

// One atomic blob per typed identity. Keep display text off the frequent
// status and power-task paths. All metadata I/O shares the bond store lock.
typedef struct {
    char name[XH_DEVICE_NAME_MAX + 1];
    char note[XH_DEVICE_NAME_MAX + 1];
} peer_labels_t;

static bool valid_stored_label(const char *field)
{
    if (field[XH_DEVICE_NAME_MAX] || (*field && !valid_device_name(field))) return false;
    // A short string is always zero-padded, including after a rename.
    for (size_t i = strlen(field) + 1; i < XH_DEVICE_NAME_MAX; ++i)
        if (field[i]) return false;
    return true;
}

static esp_err_t read_labels(const char *id, peer_labels_t *labels)
{
    nvs_handle_t h;
    size_t size = sizeof(*labels);
    esp_err_t err = nvs_open(XH_NVS_BLE_PEERS, NVS_READONLY, &h);
    if (err == ESP_OK) {
        err = nvs_get_blob(h, id, labels, &size);
        nvs_close(h);
    }
    if (err == ESP_ERR_NVS_NOT_FOUND) {
        memset(labels, 0, sizeof(*labels));
        return ESP_OK;
    }
    if (err != ESP_OK) return err;
    if (size != sizeof(*labels) || !valid_stored_label(labels->name) || !valid_stored_label(labels->note))
        return ESP_FAIL;
    return ESP_OK;
}

// Remove labels before deleting keys. Even a power cut between the two
// operations cannot pass an old owner's note to a new bond at this address.
static esp_err_t erase_labels(const char *id)
{
    nvs_handle_t h;
    xSemaphoreTake(store_lock, portMAX_DELAY);
    esp_err_t err = xh_operation() == XH_NORMAL ? nvs_open(XH_NVS_BLE_PEERS, NVS_READONLY, &h)
                                                : ESP_ERR_INVALID_STATE;
    if (err == ESP_OK) {
        nvs_close(h);
        err = nvs_open(XH_NVS_BLE_PEERS, NVS_READWRITE, &h);
        if (err == ESP_OK) {
            err = id ? nvs_erase_key(h, id) : nvs_erase_all(h);
            if (err == ESP_OK) err = nvs_commit(h);
            nvs_close(h);
        }
    }
    xSemaphoreGive(store_lock);
    return err == ESP_ERR_NVS_NOT_FOUND ? ESP_OK : err;
}

// HTTPD uses the published snapshot, never NimBLE's host-owned tables.
// A pending removal either blocks this access, or waits for it before erase.
static esp_err_t label_access(const char *id, bool require_connected)
{
    if (xh_operation() != XH_NORMAL || atomic_load(&clear_command) != CLEAR_IDLE)
        return ESP_ERR_INVALID_STATE;
    portENTER_CRITICAL(&status_lock);
    int index = peer_index(&published, id);
    bool connected = index >= 0 && published.peers[index].connected;
    bool available = published.available;
    portEXIT_CRITICAL(&status_lock);
    if (!available) return ESP_ERR_INVALID_STATE;
    if (index < 0) return ESP_ERR_NOT_FOUND;
    return require_connected && !connected ? ESP_ERR_INVALID_STATE : ESP_OK;
}

esp_err_t xh_ble_peer_labels(const char *id, char *name, char *note)
{
    if (!name || !note || !xh_ble_peer_id_valid(id)) return ESP_ERR_INVALID_ARG;
    *name = *note = 0;
    if (atomic_load(&startup) != RUNNING) return ESP_ERR_INVALID_STATE;
    peer_labels_t labels;
    xSemaphoreTake(store_lock, portMAX_DELAY);
    esp_err_t err = label_access(id, false);
    if (err == ESP_OK) err = read_labels(id, &labels);
    xSemaphoreGive(store_lock);
    if (err == ESP_OK) {
        strcpy(name, labels.name);
        strcpy(note, labels.note);
    }
    return err;
}

esp_err_t xh_ble_set_peer_label(const char *id, bool note, const char *value)
{
    if (!xh_ble_peer_id_valid(id) || !value || ((!note || *value) && !valid_device_name(value)))
        return ESP_ERR_INVALID_ARG;
    if (atomic_load(&startup) != RUNNING) return ESP_ERR_INVALID_STATE;
    peer_labels_t labels;
    xSemaphoreTake(store_lock, portMAX_DELAY);
    esp_err_t err = label_access(id, !note);
    if (err == ESP_OK) err = read_labels(id, &labels);
    char *field = note ? labels.note : labels.name;
    if (err == ESP_OK && strcmp(field, value)) {
        memset(field, 0, XH_DEVICE_NAME_MAX + 1);
        strcpy(field, value);
        nvs_handle_t h;
        err = nvs_open(XH_NVS_BLE_PEERS, NVS_READWRITE, &h);
        if (err == ESP_OK) {
            err = nvs_set_blob(h, id, &labels, sizeof(labels));
            if (err == ESP_OK) err = nvs_commit(h);
            nvs_close(h);
        }
    }
    xSemaphoreGive(store_lock);
    return err;
}

// A peer using a private address can disclose its permanent identity late
// in SMP. Never replace an existing bond, including one with MITM. NimBLE
// already holds its host lock in save(), so use the store callback directly.
static bool unused_identity(const ble_addr_t *addr)
{
    union ble_store_key key = {.sec.peer_addr = *addr};
    union ble_store_value value;
    ble_store_read_fn *read_entry = ble_hs_cfg.store_read_cb;
    return read_entry && read_entry(BLE_STORE_OBJ_TYPE_OUR_SEC, &key, &value) == BLE_HS_ENOENT &&
                         read_entry(BLE_STORE_OBJ_TYPE_PEER_SEC, &key, &value) == BLE_HS_ENOENT;
}

// NimBLE persists keys immediately after PARING_COMPLETE and before ENC_CHANGE.
// Only the physically approved procedure may write either side of the bond.
static int save(int type, const union ble_store_value *value)
{
    if (type == BLE_STORE_OBJ_TYPE_PEER_ADDR && (!saving_pair || !saved_our || !saved_peer))
        return BLE_HS_EAUTHEN;
    if (type == BLE_STORE_OBJ_TYPE_OUR_SEC || type == BLE_STORE_OBJ_TYPE_PEER_SEC) {
        if (!saving_pair || !approval_valid() || !value->sec.sc ||
            !value->sec.ltk_present || value->sec.key_size != 16) return BLE_HS_EAUTHEN;
        if (type == BLE_STORE_OBJ_TYPE_OUR_SEC) {
            if (attempted || !unused_identity(&value->sec.peer_addr)) return BLE_HS_EAUTHEN;
            // An older firmware may have erased keys without knowing labels.
            char id[XH_BLE_PEER_ID_SIZE];
            peer_id(id, &value->sec.peer_addr);
            if (!xh_ble_peer_id_valid(id) || erase_labels(id) != ESP_OK) return BLE_HS_ESTORE_FAIL;
            new_identity = value->sec.peer_addr;
            attempted = true;
        } else if (!saved_our || ble_addr_cmp(&value->sec.peer_addr, &new_identity)) {
            return BLE_HS_EAUTHEN;
        }
    }
    xSemaphoreTake(store_lock, portMAX_DELAY);
    int rc = xh_operation() == XH_RESETTING ? BLE_HS_EDISABLED : store_write(type, value);
    xSemaphoreGive(store_lock);
    if (type == BLE_STORE_OBJ_TYPE_OUR_SEC) saved_our = !rc;
    if (type == BLE_STORE_OBJ_TYPE_PEER_SEC) saved_peer = !rc;
    return rc;
}

static int delete_entry(int type, const union ble_store_key *key)
{
    xSemaphoreTake(store_lock, portMAX_DELAY);
    int rc = xh_operation() == XH_RESETTING ? BLE_HS_EDISABLED : store_delete(type, key);
    xSemaphoreGive(store_lock);
    // IDF mutates RAM before NVS. A later empty RAM scan cannot prove a
    // successful erase. Only cold startup reloads the keys from Flash.
    if (rc && rc != BLE_HS_ENOENT) {
        delete_failed = true;
        if (type == BLE_STORE_OBJ_TYPE_OUR_SEC || type == BLE_STORE_OBJ_TYPE_PEER_SEC) {
            storage_uncertain = true;
            ESP_LOGE(TAG, "Bond deletion not persisted, restart required");
        }
    }
    return rc;
}

void xh_ble_drain(void)
{
    if (atomic_load(&startup) != RUNNING) return;
    xSemaphoreTake(store_lock, portMAX_DELAY);
    xSemaphoreGive(store_lock);
}

static int no_eviction(struct ble_store_status_event *event, void *arg)
{
    return BLE_HS_ESTORE_CAP;
}

static bool valid_bond(uint16_t handle, bool require_encryption, ble_addr_t *identity_addr)
{
    struct ble_gap_conn_desc desc;
    if (ble_gap_conn_find(handle, &desc)) return false;
    if (identity_addr) *identity_addr = desc.peer_id_addr;
    if (attempted && pairing && pairing->handle == handle &&
        ble_addr_cmp(&desc.peer_id_addr, &new_identity)) return false;
    if (require_encryption && (!desc.sec_state.encrypted || !desc.sec_state.bonded || desc.sec_state.key_size != 16))
        return false;
    struct ble_store_key_sec key = {.peer_addr = desc.peer_id_addr};
    struct ble_store_value_sec bond;
    if (ble_store_read_our_sec(&key, &bond) || !bond.sc ||
        !bond.ltk_present || bond.key_size != 16) return false;
    // Preserve the authentication level of legacy MITM bonds on reconnect.
    bool mitm = bond.authenticated;
    return (!require_encryption || desc.sec_state.authenticated == mitm) &&
           !ble_store_read_peer_sec(&key, &bond) && bond.authenticated == mitm &&
           bond.sc && bond.ltk_present && bond.key_size == 16;
}

static bool trusted(uint16_t handle) { return valid_bond(handle, true, NULL); }

static link_t *authorized_link(uint16_t conn)
{
    link_t *link = lookup(conn);
    return ready && network_ble_enabled() && xh_operation() == XH_NORMAL && link && link->secure && trusted(conn) ? link : NULL;
}

static int read_version(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    if (!authorized_link(conn)) return BLE_ATT_ERR_INSUFFICIENT_AUTHOR;
    if (ctxt->op != BLE_GATT_ACCESS_OP_READ_CHR) return BLE_ATT_ERR_WRITE_NOT_PERMITTED;
    const esp_app_desc_t *app = esp_app_get_description();
    const char *end = memchr(app->version, 0, sizeof(app->version));
    if (!end || end == app->version) return BLE_ATT_ERR_UNLIKELY;
    return os_mbuf_append(ctxt->om, app->version, end - app->version) ? BLE_ATT_ERR_INSUFFICIENT_RES : 0;
}

static int access_light(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    link_t *link = authorized_link(conn);
    if (!link) return BLE_ATT_ERR_INSUFFICIENT_AUTHOR;
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        uint8_t data[XH_BLE_STATE_BYTES];
        power_light_view(NULL, &view);
        xh_ble_encode(data, view.target, view.version);
        if (os_mbuf_append(ctxt->om, data, sizeof(data))) return BLE_ATT_ERR_INSUFFICIENT_RES;
        // CoreBluetooth pauses notifications for a read. A later CCCD write
        // must not acknowledge another client's change after this snapshot.
        if (!link->subscribed) {
            link->sent = view.version;
            link->has_baseline = true;
        }
        return 0;
    }
    uint8_t data[XH_BLE_COMMAND_BYTES];
    light_patch_t patch;
    if (OS_MBUF_PKTLEN(ctxt->om) != sizeof(data) ||
        ble_hs_mbuf_to_flat(ctxt->om, data, sizeof(data), NULL))
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    if (!xh_ble_decode(data, sizeof(data), &patch)) return BLE_ATT_ERR_VALUE_NOT_ALLOWED;
    // Identical atomic admission, clamping and preference handling to /api/light.
    if (!power_light_view(&patch, &view)) return 0x80;
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
    return 0;
}

static int read_identity(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    return os_mbuf_append(ctxt->om, identity, sizeof(identity) - 1) ? BLE_ATT_ERR_INSUFFICIENT_RES : 0;
}

static int access_ota(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    link_t *link = lookup(conn);
    if (!ready || !network_ble_enabled() || !link || !link->secure || !trusted(conn) || xh_operation() == XH_RESETTING)
        return BLE_ATT_ERR_INSUFFICIENT_AUTHOR;
    uint8_t packet[XH_OTA_PACKET_SIZE];
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        xh_ble_ota_status(packet);
        return os_mbuf_append(ctxt->om, packet, XH_OTA_STATUS_SIZE) ? BLE_ATT_ERR_INSUFFICIENT_RES : 0;
    }
    unsigned len = OS_MBUF_PKTLEN(ctxt->om);
    if (!len || len > sizeof(packet) || ble_hs_mbuf_to_flat(ctxt->om, packet, len, NULL))
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    if (connected() != 1 || network_pair_deadline() || pairing) return 0x81;
    int rc = xh_ble_ota_write(conn, arg != NULL, packet, len);
    if (!rc && !arg) ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
    return rc;
}

// Frames are shorter than a full ATT read response, avoiding Read Blob
// retries on Apple and Android. All offsets are little-endian byte counts.
static int access_management(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    link_t *link = lookup(conn);
    ble_addr_t addr;
    if (!ready || !network_ble_enabled() || !link || !link->scope || link->closing || !link->secure ||
        !valid_bond(conn, true, &addr) || xh_operation() == XH_RESETTING)
        return BLE_ATT_ERR_INSUFFICIENT_AUTHOR;
    xh_management_t *job = link->management;
    char id_addr[XH_BLE_PEER_ID_SIZE];
    peer_id(id_addr, &addr);
    if (job && strcmp(job->peer_id, id_addr)) return BLE_ATT_ERR_INSUFFICIENT_AUTHOR;
    link->management_until = esp_timer_get_time() + 15000000;
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        if (!job) return BLE_ATT_ERR_UNLIKELY;
        bool done = atomic_load(&job->done);
        size_t size = done && job->reply ? strlen(job->reply) : 0;
        uint16_t header[4] = {job->id, done ? job->code : 0, job->sent, size};
        if (os_mbuf_append(ctxt->om, header, sizeof(header))) return BLE_ATT_ERR_INSUFFICIENT_RES;
        if (!done) return 0;
        unsigned mtu = ble_att_mtu(conn);
        if (mtu < 23 || size < job->sent) return BLE_ATT_ERR_UNLIKELY;
        unsigned n = size - job->sent;
        if (n > mtu - 10) n = mtu - 10;
        if (n > 232) n = 232;
        if (n && os_mbuf_append(ctxt->om, job->reply + job->sent, n)) return BLE_ATT_ERR_INSUFFICIENT_RES;
        job->sent += n;
        if (job->sent == size) discard_management(link);
        return 0;
    }
    uint16_t header[3];
    unsigned len = OS_MBUF_PKTLEN(ctxt->om);
    if (len <= sizeof(header) || os_mbuf_copydata(ctxt->om, 0, sizeof(header), header))
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    uint16_t id = header[0], pos = header[1], total = header[2];
    len -= sizeof(header);
    if (!id || total > XH_MANAGEMENT_LIMIT || pos + len > total)
        return BLE_ATT_ERR_VALUE_NOT_ALLOWED;
    if (!pos) {
        if (job && job->received == job->total && !atomic_load(&job->done)) return 0x81;
        discard_management(link);
        job = calloc(1, sizeof(*job) + total + 1);
        if (!job) return BLE_ATT_ERR_INSUFFICIENT_RES;
        job->scope = link->scope;
        memcpy(job->peer_id, id_addr, sizeof(job->peer_id));
        job->id = id;
        job->total = total;
        atomic_init(&job->refs, 1);
        atomic_init(&job->done, false);
        link->management = job;
    }
    if (!job || job->id != id || job->total != total || job->received != pos)
        return BLE_ATT_ERR_VALUE_NOT_ALLOWED;
    if (os_mbuf_copydata(ctxt->om, sizeof(header), len, job->request + pos))
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    job->received += len;
    if (job->received == total && !web_manage_async(job)) {
        discard_management(link);
        return BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    return 0;
}

enum { PAIR_CLOSED, PAIR_OPEN, PAIR_WAITING, PAIR_SECURING, PAIR_TRUSTED, PAIR_BUSY, PAIR_RESTORING };
enum { PAIR_UNAVAILABLE = 0x85 }; // Application error, do not provoke OS security retries.
static link_t *register_link(uint16_t handle);

// Public 09. Reading is side-effect free. Only writing 01 can claim the
// shared window, and the first accepted request stays tied to this link.
static int access_pairing(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    if (!ready || !network_ble_enabled() || conn == BLE_HS_CONN_HANDLE_NONE) return PAIR_UNAVAILABLE;
    // ATT may arrive before the delayed CONNECT callback, just like ENC_CHANGE.
    link_t *link = register_link(conn);
    if (!link || link->closing) return PAIR_UNAVAILABLE;
    int64_t deadline = network_pair_deadline();
    uint8_t state = PAIR_CLOSED;
    if (link->secure && trusted(conn)) state = PAIR_TRUSTED;
    else if (link->known) state = PAIR_RESTORING;
    else if (pairing == link) state = approved ? PAIR_SECURING : PAIR_WAITING;
    else if (pairing || network_pair_state() == XH_PAIR_PENDING) state = PAIR_BUSY;
    // A reconnecting client treats persistent CLOSED/OPEN as a missing bond.
    // Do not assert absence or accept a new bond against a partial store.
    else if (bonds_uncertain()) return PAIR_UNAVAILABLE;
    else if (deadline > esp_timer_get_time() && bonds < CONFIG_BT_NIMBLE_MAX_BONDS &&
             xh_operation() == XH_NORMAL && !xh_ble_ota_busy()) state = PAIR_OPEN;
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR)
        return os_mbuf_append(ctxt->om, &state, 1) ? BLE_ATT_ERR_INSUFFICIENT_RES : 0;
    uint8_t command;
    if (OS_MBUF_PKTLEN(ctxt->om) != 1 || ble_hs_mbuf_to_flat(ctxt->om, &command, 1, NULL))
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    if (command != 1) return BLE_ATT_ERR_VALUE_NOT_ALLOWED;
    if (state == PAIR_WAITING || state == PAIR_SECURING) return 0;
    if (state != PAIR_OPEN) return PAIR_UNAVAILABLE;
    request_id = network_pair_request();
    if (!request_id) return PAIR_UNAVAILABLE;
    pairing = link;
    link->deadline = deadline;
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
    return 0;
}

static const struct ble_gatt_chr_def characteristics[] = {
    {.uuid = &identity_uuid.u, .access_cb = read_identity, .flags = BLE_GATT_CHR_F_READ},
    {.uuid = &control_uuid.u, .access_cb = access_light, .min_key_size = 16,
     .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC |
              BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_ENC},
    {.uuid = &state_uuid.u, .access_cb = access_light, .val_handle = &state_handle, .min_key_size = 16,
     .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC |
              BLE_GATT_CHR_F_NOTIFY | BLE_GATT_CHR_F_NOTIFY_INDICATE_ENC},
    // Append only, preserving all pre-OTA light and CCCD handles.
    {.uuid = &ota_uuid.u, .access_cb = access_ota, .min_key_size = 16,
     .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC |
              BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_ENC},
    {.uuid = &data_uuid.u, .access_cb = access_ota, .arg = (void *)&data_uuid, .min_key_size = 16,
     .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_ENC},
    {.uuid = &version_uuid.u, .access_cb = read_version, .min_key_size = 16,
     .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC},
    {.uuid = &management_uuid.u, .access_cb = access_management, .min_key_size = 16,
     .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC |
              BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_ENC},
    {.uuid = &pairing_uuid.u, .access_cb = access_pairing, .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_WRITE},
    {0},
};

static const struct ble_gatt_svc_def services[] = {
    {.type = BLE_GATT_SVC_TYPE_PRIMARY, .uuid = &service_uuid.u, .characteristics = characteristics},
    {0},
};

// A single pending event coalesces slider writes. Per-link version tracking
// retries the latest snapshot only for a congested link, including LAN changes.
static void notify_changes(void)
{
    bool sampled = false;
    uint8_t data[XH_BLE_STATE_BYTES];
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) {
        link_t *link = &links[i];
        if (!link->used || !link->subscribed || !link->secure) continue;
        if (!sampled) {
            power_light_view(NULL, &view);
            xh_ble_encode(data, view.target, view.version);
            sampled = true;
        }
        if (link->sent == view.version || !trusted(link->handle) || xh_operation() != XH_NORMAL)
            continue;
        struct os_mbuf *payload = ble_hs_mbuf_from_flat(data, sizeof(data));
        if (payload && !ble_gatts_notify_custom(link->handle, state_handle, payload))
            link->sent = view.version;
    }
}

static int on_gap(struct ble_gap_event *event, void *arg);

static void advertise(bool enable)
{
    if (!ready || !ble_hs_synced()) return;
    char name[XH_BLE_NAME_MAX + 1];
    xh_ble_name(name);
    bool changed = strcmp(name, ble_svc_gap_device_name()) != 0;
    bool active = ble_gap_adv_active();
    if (!enable || (changed && active)) {
        if (active && ble_gap_adv_stop()) return;
        advertising = false;
        if (enable) {
            // NimBLE requires a separate host event to restart after a stop.
            ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
            return;
        }
    }
    // Even with both connection slots occupied, keep the readable GAP name current.
    if (changed && ble_svc_gap_device_name_set(name)) return; // Retry on the next tick.
    // The controller stops advertising before NimBLE reports CONNECT.
    // Do not race remote feature discovery by filling that slot again.
    if (!enable || advertising || active) return;
    const struct ble_hs_adv_fields adv = {
        .flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP,
        .uuids128 = &service_uuid, .num_uuids128 = 1, .uuids128_is_complete = 1,
    };
    const struct ble_hs_adv_fields response = {
        .name = (const uint8_t *)name, .name_len = strlen(name),
        .name_is_complete = 1,
    };
    const struct ble_gap_adv_params params = {
        .conn_mode = BLE_GAP_CONN_MODE_UND, .disc_mode = BLE_GAP_DISC_MODE_GEN,
        .itvl_min = 160, .itvl_max = 192,
    };
    int rc = ble_gap_adv_set_fields(&adv);
    if (!rc) rc = ble_gap_adv_rsp_set_fields(&response);
    if (!rc) rc = ble_gap_adv_start(address_type, NULL, BLE_HS_FOREVER, &params, on_gap, NULL);
    advertising = !rc;
    if (rc) ESP_LOGW(TAG, "Advertising unavailable rc=%d", rc);
}

// NimBLE enumerates only OUR_SEC in ble_store_util_bonded_peers(). A power
// loss between the two NVS operations can leave either half on its own.
// Preserve those identities until an authorized clear, including across boot.
enum { BOND_LIMIT = CONFIG_BT_NIMBLE_MAX_BONDS };

// IDF 6.1 ble_store_nvs.c loads our_sec_1..5 and peer_sec_1..5 separately.
// Its initializer returns void, even if an invalid blob stopped the load.
// Check both counts and lengths without reading key material into the app.
static bool stored_count(nvs_handle_t storage, char *key, int expected)
{
    char *slot = key + strlen(key) - 1;
    for (int i = 1; i <= BOND_LIMIT; ++i) {
        *slot = '0' + i;
        size_t size = 0;
        esp_err_t err = nvs_get_blob(storage, key, NULL, &size);
        if (err == ESP_ERR_NVS_NOT_FOUND) continue;
        if (err != ESP_OK || size != sizeof(struct ble_store_value_sec)) return false;
        --expected;
    }
    return !expected;
}

static bool stored_bonds_match(int ours, int theirs, bool preflight)
{
    nvs_handle_t storage;
    // NimBLE creates the namespace during startup, even on a fresh device.
    esp_err_t err = nvs_open(XH_NVS_BLE, NVS_READONLY, &storage);
    if (err != ESP_OK) return preflight && err == ESP_ERR_NVS_NOT_FOUND;
    char local[] = "our_sec_1", peer[] = "peer_sec_1";
    bool valid = stored_count(storage, local, ours) && stored_count(storage, peer, theirs);
    nvs_close(storage);
    return valid;
}

static bool read_bonds(ble_addr_t peers[2 * BOND_LIMIT], int *count, bool verify)
{
    snapshot.peer_count = 0;
    memset(snapshot.peers, 0, sizeof(snapshot.peers));
    int ours = 0, theirs = 0, matched = 0;
    int rc = ble_store_util_bonded_peers(peers, &ours, BOND_LIMIT);
    if (rc) goto failed;
    *count = ours;
    for (; theirs < BOND_LIMIT; ++theirs) {
        struct ble_store_key_sec key = {.peer_addr = *BLE_ADDR_ANY, .idx = theirs};
        struct ble_store_value_sec value;
        rc = ble_store_read_peer_sec(&key, &value);
        if (rc == BLE_HS_ENOENT) break;
        if (rc) goto failed;
        int i = 0;
        while (i < ours && ble_addr_cmp(&peers[i], &value.peer_addr)) ++i;
        if (i == ours) peers[(*count)++] = value.peer_addr;
        else ++matched;
    }
    // The more populated table limits how many fresh bonds will fit.
    bonds = ours > theirs ? ours : theirs;
    if (verify && !stored_bonds_match(ours, theirs, false)) {
        if (!incomplete_bonds) ESP_LOGW(TAG, "Cannot verify persisted BLE bindings");
        incomplete_bonds = true;
        return false;
    }
    incomplete_bonds = matched != ours || matched != theirs;
    for (int i = 0; i < *count; ++i) {
        // BLE_ADDR_ANY is the store wildcard and must never reach unpair.
        if (peers[i].type > BLE_ADDR_RANDOM_ID || !ble_addr_cmp(&peers[i], BLE_ADDR_ANY)) {
            incomplete_bonds = true;
            return false;
        }
        peer_id(snapshot.peers[i].id, &peers[i]);
    }
    snapshot.peer_count = *count;
    return true;
failed:
    ESP_LOGW(TAG, "Bond scan rc=%d", rc);
    incomplete_bonds = true;
    return false;
}

static bool refresh_bonds(bool verify)
{
    ble_addr_t peers[2 * BOND_LIMIT];
    int count;
    return read_bonds(peers, &count, verify);
}

static bool can_enroll(int64_t now)
{
    return !bonds_uncertain() && bonds < CONFIG_BT_NIMBLE_MAX_BONDS && network_pair_deadline() > now;
}

// Two existing peers at window entry: keep the newer one. A scope is
// monotonic across disconnects, unlike handles and link table indices.
// After that, reject the newcomer instead of rotating the surviving peer.
static void reserve_pairing_slot(link_t *incoming)
{
    link_t *a = &links[0], *b = &links[1];
    if (!a->used || !b->used || a->closing || b->closing ||
        !a->known || !b->known || pairing) return;
    link_t *victim = incoming ? incoming : (a->scope < b->scope ? a : b);
    if (incoming) {
        // IDF sets LE data length immediately after the CONNECT callback.
        // Revoke access now, then terminate on the next host event so the
        // controller never receives that setup command on a closing link.
        revoke_link(victim);
        ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
    } else {
        ESP_LOGI(TAG, "Reserving a slot for BLE pairing");
        close_link(victim);
    }
}

// True while SW2 approval is being finalized. Keep advertising stopped
// across ticks, including when a disconnect or advertising stop is delayed.
static bool update_pairing(bool normal, int64_t now)
{
    if (!pairing) return false;
    int decision = network_pair_result(request_id);
    if (!normal || decision < 0 || pairing->closing || now >= pairing->deadline) {
        cancel_pair();
        return false;
    }
    if (approved || !decision) return approved;
    int64_t end = now + 30000000;
    if (pairing->deadline > end) pairing->deadline = end;

    // The SMP level is host-wide. Wait for the controller to stop
    // advertising and for any untrusted or retiring link to leave.
    advertise(false);
    if (ble_gap_adv_active()) return true;
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) {
        link_t *other = &links[i];
        if (other->used && other != pairing && (other->closing || !other->secure)) {
            close_link(other);
            return true; // Wait for DISCONNECT without blocking the host task.
        }
    }
    approved = true;
    ble_hs_cfg.sm_sec_lvl = 2;
    int rc = ble_gap_security_initiate(pairing->handle);
    if (rc && rc != BLE_HS_EALREADY) cancel_pair();
    return approved;
}

static void update(struct ble_npl_event *event)
{
    if (!ready) {
        if (!reset_pending && atomic_load(&timer_failed) && ble_hs_synced()) on_sync();
        return;
    }
    bool normal = !xh_ble_ota_busy() && xh_operation() == XH_NORMAL && network_ble_enabled();
    int64_t now = esp_timer_get_time();
    bool securing = update_pairing(normal, now);
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) {
        link_t *link = &links[i];
        if (link->closing && now >= link->deadline) {
            recover_host(BLE_HS_ETIMEOUT);
            return;
        }
        if (link->management && now >= link->management_until) discard_management(link);
        if (link->used && (!network_ble_enabled() || link->closing || (!link->secure && now >= link->deadline) ||
                           xh_operation() == XH_RESETTING)) close_link(link);
    }
    bool open = can_enroll(now);
    if (normal && open) reserve_pairing_slot(NULL);
    advertise(normal && !securing && (bonds || (open && !pairing)) &&
              connected() < CONFIG_BT_NIMBLE_MAX_CONNECTIONS);
    if (normal) notify_changes();
    publish();
}

static bool arm_timer(void)
{
    ble_npl_time_t delay = ble_npl_time_ms_to_ticks32(connected() ? 100 : 500);
    for (unsigned n = 0; n < 3; ++n) {
        if (!ble_npl_callout_reset(&timer, delay)) {
            atomic_store(&timer_failed, false);
            return true;
        }
    }
    atomic_store(&timer_failed, true);
    ESP_LOGE(TAG, "BLE timer failed");
    return false;
}

static void tick(struct ble_npl_event *event)
{
    if (!arm_timer()) {
        recover_host(BLE_HS_ETIMEOUT);
        return;
    }
    // NimBLE retries controller synchronization itself. If only our local
    // address or store read failed, there will be no second sync callback.
    if (!ready && !reset_pending && ble_hs_synced()) on_sync();
    else update(NULL);
}

// ESP-IDF reports CONNECT after remote feature discovery. A bonded central
// can restore encryption (and its CCCD) before that callback arrives.
static link_t *register_link(uint16_t handle)
{
    link_t *link = lookup(handle);
    if (link) {
        // A private address can resolve after the first public ATT read.
        // Never reclassify the candidate while its fresh keys are being saved.
        if (!link->closing && !link->known && link != pairing && valid_bond(handle, false, NULL)) {
            link->known = true;
            if (can_enroll(esp_timer_get_time())) reserve_pairing_slot(link);
        }
        return link;
    }
    if (ready && network_ble_enabled() && !xh_ble_ota_busy() && xh_operation() == XH_NORMAL) {
        for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) {
            if (links[i].used) continue;
            if (last_scope == UINT64_MAX) break;
            bool known = valid_bond(handle, false, NULL);
            if (approved) break;
            links[i] = (link_t){.used = true, .handle = handle, .scope = ++last_scope, .known = known,
                                .deadline = esp_timer_get_time() + 15000000};
            if (known && can_enroll(esp_timer_get_time())) reserve_pairing_slot(&links[i]);
            return &links[i];
        }
    }
    ble_gap_terminate(handle, BLE_ERR_REM_USER_CONN_TERM);
    return NULL;
}

static void remove_link(uint16_t handle)
{
    xh_ble_ota_disconnect(handle);
    link_t *link = lookup(handle);
    if (!link) return;
    if (pairing == link) finish_pair(false);
    retire_management(link);
    *link = (link_t){0};
}

static int on_gap(struct ble_gap_event *event, void *arg)
{
    link_t *link;
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        advertising = false;
        if (!event->connect.status) {
            link = register_link(event->connect.conn_handle);
            if (!link || link->closing || link == pairing) break;
            link->secure = link->known && trusted(link->handle);
            if (link->known && !link->secure) {
                int rc = ble_gap_security_initiate(link->handle);
                if (rc && rc != BLE_HS_EALREADY) close_link(link);
            }
        } else {
            // A disconnect before the initial CONNECT is reported only here.
            remove_link(event->connect.conn_handle);
            if (event->connect.status != BLE_HS_EAGAIN)
                ble_gap_terminate(event->connect.conn_handle, BLE_ERR_REM_USER_CONN_TERM);
        }
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        remove_link(event->disconnect.conn.conn_handle);
        break;
    case BLE_GAP_EVENT_TERM_FAILURE:
        link = lookup(event->term_failure.conn_handle);
        if (link && link->closing) recover_host(BLE_HS_ECONTROLLER);
        break;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        advertising = false;
        break;
    case BLE_GAP_EVENT_REPEAT_PAIRING:
        return BLE_GAP_REPEAT_PAIRING_IGNORE;
    case BLE_GAP_EVENT_PASSKEY_ACTION:
        // No OOB, passkey or numeric-comparison fallback for Just Works.
        link = lookup(event->passkey.conn_handle);
        if (link && link == pairing) cancel_pair();
        else if (link) close_link(link);
        break;
    case BLE_GAP_EVENT_PARING_COMPLETE: // IDF spelling. Called immediately before key storage.
        saving_pair = approval_valid() && pairing->handle == event->pairing_complete.conn_handle &&
                      !event->pairing_complete.status;
        return 0;
    case BLE_GAP_EVENT_IDENTITY_RESOLVED:
        if (lookup(event->identity_resolved.conn_handle))
            register_link(event->identity_resolved.conn_handle);
        break;
    case BLE_GAP_EVENT_ENC_CHANGE:
        saving_pair = false;
        link = event->enc_change.status ? lookup(event->enc_change.conn_handle) :
                                        register_link(event->enc_change.conn_handle);
        if (link && !link->closing) {
            link->secure = !event->enc_change.status &&
                           (link->known || link == pairing) && trusted(link->handle);
            if (link == pairing) {
                link->secure = link->secure && saved_our && saved_peer && approval_valid();
                link->known = link->secure;
                finish_pair(link->secure);
            }
            if (!link->secure) close_link(link);
            refresh_bonds(false);
            ESP_LOGI(TAG, "Secure=%u status=%d bonds=%u", link->secure, event->enc_change.status, bonds);
        }
        break;
    case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.attr_handle != state_handle) return 0;
        link = lookup(event->subscribe.conn_handle);
        if (link) {
            link->subscribed = event->subscribe.cur_notify;
            if (link->subscribed && !link->has_baseline) {
                // A first subscription without a read starts at the current target.
                power_light_view(NULL, &view);
                link->sent = view.version;
                link->has_baseline = true;
            }
        }
        break;
    default:
        return 0;
    }
    // Restart advertising only after NimBLE has finished this GAP event.
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
    return 0;
}

static bool unpair_targets_identity(const ble_addr_t *addr)
{
    // IDF's ble_gap_unpair also accepts a private address and resolves it
    // through this table. Reject a stale mapping to any other identity.
    union ble_store_key key = {.rpa_rec.peer_rpa_addr = *addr};
    union ble_store_value value;
    int rc = ble_store_read(BLE_STORE_OBJ_TYPE_PEER_ADDR, &key, &value);
    return rc == BLE_HS_ENOENT || (!rc && !ble_addr_cmp(addr, &value.rpa_rec.peer_addr));
}

static esp_err_t forget_peer(void)
{
    ble_addr_t peers[2 * BOND_LIMIT];
    int count;
    if (storage_uncertain || !read_bonds(peers, &count, true)) return ESP_FAIL;
    // Resolve again on the host. A stale row or an address with the same
    // bytes but another type must never remove a different bond.
    int target = peer_index(&snapshot, clear_id);
    if (target < 0) return ESP_ERR_NOT_FOUND;
    if (!unpair_targets_identity(&peers[target])) return ESP_FAIL;
    bool retiring[CONFIG_BT_NIMBLE_MAX_CONNECTIONS] = {false};
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) {
        if (!links[i].used || links[i].closing) continue;
        struct ble_gap_conn_desc desc;
        if (ble_gap_conn_find(links[i].handle, &desc)) return ESP_ERR_INVALID_STATE;
        retiring[i] = !ble_addr_cmp(&desc.peer_id_addr, &peers[target]);
    }
    // The controller cannot update its resolving list while advertising.
    advertise(false);
    if (ble_gap_adv_active() || atomic_load(&clear_command) == CLEAR_CANCELLED ||
        xh_operation() != XH_NORMAL || xh_ble_ota_busy()) return ESP_ERR_INVALID_STATE;
    if (erase_labels(clear_id) != ESP_OK) return ESP_FAIL;
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i)
        if (retiring[i]) close_link(&links[i]);
    delete_failed = false;
    int rc = ble_gap_unpair(&peers[target]);
    if (!refresh_bonds(true)) storage_uncertain = true;
    if (storage_uncertain || rc || delete_failed || snapshot.peer_count + 1 != (unsigned)count ||
        peer_index(&snapshot, clear_id) >= 0) return ESP_FAIL;
    return ESP_OK;
}

static esp_err_t forget_bonds(bool local)
{
    ble_addr_t peers[2 * BOND_LIMIT];
    int count;
    if (storage_uncertain || !read_bonds(peers, &count, true)) return ESP_FAIL;
    if (local && bonds < BOND_LIMIT && !incomplete_bonds) return ESP_ERR_INVALID_STATE;
    if (erase_labels(NULL) != ESP_OK) return ESP_FAIL;
    cancel_pair();
    network_pair_cancel();
    advertise(false);
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i)
        if (links[i].used) close_link(&links[i]);
    delete_failed = false;
    int rc = 0;
    for (int i = 0; i < count && !rc; ++i) {
        if (atomic_load(&clear_command) == CLEAR_CANCELLED || xh_operation() != XH_NORMAL) break;
        rc = ble_gap_unpair(&peers[i]);
    }
    if (!refresh_bonds(true)) storage_uncertain = true;
    if (storage_uncertain || rc || delete_failed || bonds || incomplete_bonds) return ESP_FAIL;
    return ESP_OK;
}

static void apply_command(struct ble_npl_event *event)
{
    int kind = atomic_exchange(&clear_command, CLEAR_RUNNING);
    if (kind != CLEAR_ADMIN && kind != CLEAR_LOCAL && kind != CLEAR_ONE) {
        atomic_store(&clear_command, CLEAR_IDLE);
        return;
    }
    result = ESP_ERR_INVALID_STATE;
    if (ready && !xh_ble_ota_busy() && xh_operation() == XH_NORMAL) {
        if (kind != CLEAR_ONE) {
            result = forget_bonds(kind == CLEAR_LOCAL);
            update(NULL);
        } else if (!pairing && network_ble_removal_begin()) {
            result = forget_peer();
            update(NULL);
            network_ble_removal_end();
        }
    }
    if (atomic_exchange(&clear_command, CLEAR_DONE) == CLEAR_CANCELLED)
        atomic_store(&clear_command, CLEAR_IDLE);
}

// The HTTP and Wi-Fi tasks share a single host command. Withdraw a request
// still queued after 3 s. An in-progress erase gets up to 3 s more, and a
// late completion must retire its own command before another can start.
static esp_err_t clear_bonds(int kind, const char *id)
{
    int idle = CLEAR_IDLE;
    if (atomic_load(&startup) != RUNNING ||
        !atomic_compare_exchange_strong(&clear_command, &idle, CLEAR_RESERVED)) return ESP_ERR_INVALID_STATE;
    // A timed-out caller may release its own buffer before the host runs.
    if (kind == CLEAR_ONE) memcpy(clear_id, id, sizeof(clear_id));
    atomic_store(&clear_command, kind);
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &command_event);
    for (unsigned phase = 0; phase < 2; ++phase) {
        int64_t deadline = esp_timer_get_time() + 3000000;
        while (atomic_load(&clear_command) != CLEAR_DONE && esp_timer_get_time() < deadline)
            vTaskDelay(1);
        if (atomic_compare_exchange_strong(&clear_command, &kind, CLEAR_CANCELLED)) return ESP_ERR_TIMEOUT;
        if (kind == CLEAR_DONE) break;
    }
    esp_err_t err = result;
    atomic_store(&clear_command, CLEAR_IDLE);
    return err;
}

esp_err_t xh_ble_remove(const char *id)
{
    if (!xh_ble_peer_id_valid(id)) return ESP_ERR_INVALID_ARG;
    return clear_bonds(CLEAR_ONE, id);
}

esp_err_t xh_ble_clear(void) { return clear_bonds(CLEAR_ADMIN, NULL); }
esp_err_t xh_ble_clear_local(void) { return clear_bonds(CLEAR_LOCAL, NULL); }

static void on_reset(int reason)
{
    xh_ble_ota_reset();
    ready = advertising = reset_pending = false;
    finish_pair(false);
    for (unsigned i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; i++) retire_management(&links[i]);
    memset(links, 0, sizeof(links));
    publish();
    ESP_LOGW(TAG, "Host reset reason=%d", reason);
}

static void on_sync(void)
{
    ready = false;
    if (atomic_load(&timer_failed) && !arm_timer()) return;
    if (ble_hs_id_infer_auto(0, &address_type) || !state_handle) return;
    // ESP-IDF can reinstall its store callbacks while initializing privacy.
    if (ble_hs_cfg.store_write_cb != save) {
        store_write = ble_hs_cfg.store_write_cb;
        ble_hs_cfg.store_write_cb = save;
    }
    if (ble_hs_cfg.store_delete_cb != delete_entry) {
        store_delete = ble_hs_cfg.store_delete_cb;
        ble_hs_cfg.store_delete_cb = delete_entry;
    }
    if (!refresh_bonds(true)) {
        publish();
        return;
    }
    // Invalidate stale GATT caches for previously bonded pre-OTA centrals.
    if (bonds) ble_svc_gatt_changed(1, 0xffff);
    ready = true;
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
}

static void host(void *arg)
{
    arm_timer();
    nimble_port_run();
    vTaskDelete(NULL);
}

// Only the winner of the startup transition touches the IDF port. Retrying
// an incompletely deinitialized controller would corrupt the next instance.
static int start_once(void)
{
    state_handle = 0;
    esp_err_t err = nimble_port_init();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "NimBLE init: %s", esp_err_to_name(err));
        return RETRY;
    }
    ble_store_config_init();
    ble_hs_cfg.store_status_cb = no_eviction;
    ble_hs_cfg.reset_cb = on_reset;
    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.sm_io_cap = BLE_HS_IO_NO_INPUT_OUTPUT;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_mitm = 0;
    ble_hs_cfg.sm_sc = 1;
    // IDF's sm_sc_only requires MITM for every encrypted ATT attribute.
    // Legacy SMP is compiled out instead. Both stored SC keys must be 128 bits.
    ble_hs_cfg.sm_sc_only = 0;
    ble_hs_cfg.sm_sec_lvl = 1;
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ID;
    ble_svc_gap_init();
    ble_svc_gatt_init();
    char name[XH_BLE_NAME_MAX + 1];
    xh_ble_name(name);
    int rc = ble_svc_gap_device_name_set(name);
    if (!rc) rc = ble_gatts_count_cfg(services);
    if (!rc) rc = ble_gatts_add_svcs(services);
    if (!rc) rc = ble_npl_callout_init(&timer, nimble_port_get_dflt_eventq(), tick, NULL);
    if (!rc) {
        store_lock = xSemaphoreCreateMutexStatic(&store_buf);
        ble_npl_event_init(&update_event, update, NULL);
        ble_npl_event_init(&command_event, apply_command, NULL);
        if (xTaskCreate(host, "xh_nimble", CONFIG_BT_NIMBLE_HOST_TASK_STACK_SIZE,
                        NULL, configMAX_PRIORITIES - 4, NULL) == pdPASS) return RUNNING;
        ble_npl_callout_deinit(&timer);
        ble_npl_event_deinit(&command_event);
        ble_npl_event_deinit(&update_event);
    }
    ESP_LOGE(TAG, "BLE unavailable, GATT rc=%d", rc);
    return nimble_port_deinit() == ESP_OK ? RETRY : UNAVAILABLE;
}

void xh_ble_start(void)
{
    int expected = COLD;
    if (!atomic_compare_exchange_strong(&startup, &expected, STARTING)) return;
    empty_before_start = stored_bonds_match(0, 0, true);
    int state = start_once();
    for (unsigned attempt = 1; state == RETRY && attempt <= 2; ++attempt) {
        vTaskDelay(pdMS_TO_TICKS(250 * attempt));
        state = start_once();
    }
    atomic_store(&startup, state);
}

bool xh_ble_store_empty(void)
{
    // RETRY is published only after all startup attempts have ended without
    // a host. A running host never returns to RETRY, even during a reset.
    return atomic_load(&startup) == RETRY && empty_before_start;
}

void xh_ble_retry(void)
{
    // Wi-Fi worker only. Allow one extra attempt per distinct SW1 window.
    static int64_t last_window;
    int64_t window = network_pair_deadline();
    if (!window || window == last_window || xh_operation() != XH_NORMAL) return;
    int expected = RETRY;
    if (atomic_compare_exchange_strong(&startup, &expected, STARTING)) {
        last_window = window;
        atomic_store(&startup, start_once());
    } else if (expected == RUNNING && atomic_load(&timer_failed)) {
        last_window = window;
        ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &update_event);
    }
}

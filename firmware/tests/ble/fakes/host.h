#pragma once
// Host fixtures only. Use ESP-IDF's real event, attribute and storage declarations.
#include <assert.h>
#include <string.h>
#include "ble-control.h"
#include "ble-management.h"
#include "web-session.h"
#include "ble-ota.h"
#include "ble-protocol.h"
#include "xuanhui-hub.h"
#include "identity.h"
#include "nvs.h"
#include "esp_app_desc.h"
#include "power.h"
#include "host/ble_hs.h"
#include "nimble/nimble_port.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

enum { PHONE = 0, TABLET = 1, GUEST = 2, MAC = 3, FIFTH = 4, MAX_HANDLE, STATE_HANDLE = 12 };
static struct {
    struct ble_gap_sec_state security;
    struct ble_store_value_sec our, peer;
    unsigned requests, closes, notifications;
    uint8_t last[XH_BLE_STATE_BYTES];
    bool congested;
} central[MAX_HANDLE];

static int64_t now = 100;
static xh_operation_t operation;
static light_view_t light = {.target = XH_LIGHT_DEFAULT_TARGET, .version = 1};
static bool broadcasting;
static const char *desired_name = "玄晖 B9F8";
static char gap_name[XH_BLE_NAME_MAX + 1], scan_name[XH_BLE_NAME_MAX + 1];
static bool fail_gap_name, fail_scan_name;
static unsigned scan_writes;
enum { FAIL_BOTH = -1 };
static int fail_write;
static bool fail_delete, skip_unpair, conflicting_mapping;
static unsigned port_starts, port_stops, fail_init, fail_services, fail_callout, fail_arm;
static unsigned fail_address, fail_enumerate, reset_requests;
static int reset_reason;
enum { FLASH_OK, FLASH_NEW, FLASH_CLOSED, FLASH_IO, FLASH_BAD_SIZE, FLASH_OUR_ONLY, FLASH_PEER_ONLY };
static unsigned flash_case;
static bool nvs_opened;
enum { LABELS = 43 };
typedef struct {
    char key[XH_BLE_PEER_ID_SIZE];
    uint8_t data[2 * (XH_DEVICE_NAME_MAX + 1)];
    size_t len;
} label_entry_t;
static label_entry_t saved_labels[MAX_HANDLE], staged_labels[MAX_HANDLE];
static bool label_space, label_writable, fail_label_write, fail_label_commit, fail_label_erase;
static unsigned label_writes;

static label_entry_t *label_entry(label_entry_t *table, const char *key)
{
    assert(xh_ble_peer_id_valid(key));
    for (unsigned i = 0; i < MAX_HANDLE; ++i)
        if (!strcmp(table[i].key, key)) return &table[i];
    return NULL;
}

esp_err_t nvs_open(const char *name, int mode, nvs_handle_t *handle)
{
    if (!strcmp(name, "xh_ble_peers")) {
        assert(!nvs_opened);
        if (!label_space && mode == NVS_READONLY) return ESP_ERR_NVS_NOT_FOUND;
        label_writable = mode == NVS_READWRITE;
        nvs_opened = label_space = true;
        *handle = LABELS;
        memcpy(staged_labels, saved_labels, sizeof(saved_labels));
        return ESP_OK;
    }
    assert(!nvs_opened && !strcmp(name, "nimble_bond") && mode == NVS_READONLY);
    if (flash_case == FLASH_NEW) return ESP_ERR_NVS_NOT_FOUND;
    if (flash_case == FLASH_CLOSED) return ESP_FAIL;
    nvs_opened = true;
    *handle = 42;
    return ESP_OK;
}
void nvs_close(nvs_handle_t handle)
{
    assert(nvs_opened && (handle == 42 || handle == LABELS));
    nvs_opened = false;
}
esp_err_t nvs_commit(nvs_handle_t handle)
{
    assert(nvs_opened && handle == LABELS && label_writable);
    if (fail_label_commit) return ESP_FAIL;
    memcpy(saved_labels, staged_labels, sizeof(saved_labels));
    return ESP_OK;
}
esp_err_t nvs_erase_key(nvs_handle_t handle, const char *key)
{
    assert(nvs_opened && handle == LABELS && label_writable);
    label_entry_t *entry = label_entry(staged_labels, key);
    if (!entry) return ESP_ERR_NVS_NOT_FOUND;
    if (fail_label_erase) return ESP_FAIL;
    memset(entry, 0, sizeof(*entry));
    return ESP_OK;
}
esp_err_t nvs_erase_all(nvs_handle_t handle)
{
    assert(nvs_opened && handle == LABELS && label_writable);
    if (fail_label_erase) return ESP_FAIL;
    memset(staged_labels, 0, sizeof(staged_labels));
    return ESP_OK;
}
esp_err_t nvs_set_blob(nvs_handle_t handle, const char *key, const void *data, size_t length)
{
    assert(nvs_opened && handle == LABELS && label_writable);
    if (fail_label_write) return ESP_FAIL;
    label_entry_t *entry = label_entry(staged_labels, key);
    for (unsigned i = 0; !entry && i < MAX_HANDLE; ++i)
        if (!staged_labels[i].len) entry = &staged_labels[i];
    assert(entry && data && length == sizeof(entry->data));
    strcpy(entry->key, key);
    memcpy(entry->data, data, length);
    entry->len = length;
    ++label_writes;
    return ESP_OK;
}
esp_err_t nvs_get_blob(nvs_handle_t handle, const char *key, void *data, size_t *length)
{
    if (handle == LABELS) {
        assert(nvs_opened && length);
        label_entry_t *entry = label_entry(staged_labels, key);
        if (!entry) return ESP_ERR_NVS_NOT_FOUND;
        if (data) {
            assert(*length >= entry->len);
            memcpy(data, entry->data, entry->len);
        }
        *length = entry->len;
        return ESP_OK;
    }
    assert(nvs_opened && handle == 42 && !data && length);
    bool ours = !strncmp(key, "our_sec_", 8);
    assert(ours || !strncmp(key, "peer_sec_", 9));
    const char *slot = key + (ours ? 8 : 9);
    unsigned h = *slot - '1';
    assert(h < MAX_HANDLE && !slot[1]);
    if (flash_case == FLASH_IO) return ESP_FAIL;
    if (flash_case == FLASH_BAD_SIZE && ours && h == 0) {
        *length = sizeof(struct ble_store_value_sec) - 1;
        return ESP_OK;
    }
    // Reproduce an interrupted SDK load. The RAM enumeration is now missing
    // an entry that is still present on Flash, potentially after a gap.
    bool missing = (flash_case == FLASH_OUR_ONLY && ours && h == 0) ||
                   (flash_case == FLASH_PEER_ONLY && !ours && h == MAX_HANDLE - 1);
    if (!missing && !(ours ? central[h].our.ltk_present : central[h].peer.ltk_present))
        return ESP_ERR_NVS_NOT_FOUND;
    *length = sizeof(struct ble_store_value_sec);
    return ESP_OK;
}
static ble_gap_event_fn *gap;
enum { IDENTITY = 2, CONTROL, STATE, OTA_CONTROL, OTA_DATA, APP_VERSION, MANAGEMENT, PAIRING };
static const struct ble_gatt_chr_def *characteristic[PAIRING + 1];
static esp_app_desc_t app = {.version = "1.0.0-dev-no-pd"};
const esp_app_desc_t *esp_app_get_description(void) { return &app; }
static unsigned service_changes;
static ble_npl_event_fn *poll, *handlers[2];
static int handler_count;
struct ble_hs_cfg ble_hs_cfg;

static bool enabled = true, reject_job;
static xh_management_t *pending;
static web_session_pool_t web_sessions;
void web_forget_ble_sessions(uint64_t scope)
{
    assert(scope);
    if (pending && pending->scope == scope) assert(!management_attached(pending));
    session_clear_ble_scope(&web_sessions, scope);
}
bool network_ble_enabled(void) { return enabled; }
static uint32_t ticket, issued;
static int decision;
static int64_t until;
static bool accepted;
static unsigned finished;

int64_t network_pair_deadline(void) { return until > now && !decision ? until : 0; }
xh_pair_state_t network_pair_state(void)
{
    if (!network_pair_deadline()) return XH_PAIR_IDLE;
    return ticket ? XH_PAIR_PENDING : XH_PAIR_OPEN;
}
uint32_t network_pair_request(void)
{
    if (ticket || !network_pair_deadline()) return 0;
    ticket = ++issued;
    return ticket;
}
int network_pair_result(uint32_t id)
{
    return id == ticket && until > now ? decision : -1;
}
void network_pair_finish(uint32_t id, bool success)
{
    assert(id && ticket == id);
    ++finished;
    accepted = success;
    ticket = 0;
    until = 0;
}
void network_pair_cancel(void) { decision = -1; until = 0; }

static bool removing, reject_removal;
bool network_ble_removal_begin(void)
{
    assert(!removing);
    if (reject_removal || until > now) return false;
    removing = true;
    return true;
}
void network_ble_removal_end(void)
{
    assert(removing);
    removing = false;
}

uint16_t ble_att_mtu(uint16_t h) { return h == PHONE ? 23 : 247; }
bool web_manage_async(xh_management_t *job)
{
    assert(job->scope && job->received == job->total && job->request[job->total] == 0);
    if (reject_job) return false;
    assert(!pending);
    atomic_fetch_add(&job->refs, 1);
    pending = job;
    return true;
}

// Capture the GATT/worker boundary. No Flash or manifest verification in this fixture.
static struct {
    unsigned writes, reads, disconnects, resets, len;
    uint16_t conn, disconnected;
    bool busy, is_data;
    int result;
    uint8_t packet[XH_OTA_PACKET_SIZE];
} ota;

bool xh_ble_ota_busy(void) { return ota.busy; }
void xh_ble_ota_disconnect(uint16_t conn)
{
    ++ota.disconnects;
    ota.disconnected = conn;
    if (conn == ota.conn) ota.busy = false;
}
void xh_ble_ota_reset(void) { ++ota.resets; ota.busy = false; }
void xh_ble_ota_status(uint8_t out[XH_OTA_STATUS_SIZE])
{
    ++ota.reads;
    for (unsigned i = 0; i < XH_OTA_STATUS_SIZE; ++i) out[i] = i + 1;
}
int xh_ble_ota_write(uint16_t conn, bool is_data, const uint8_t *bytes, unsigned len)
{
    assert(len && len <= sizeof(ota.packet));
    ++ota.writes;
    ota.conn = conn;
    ota.is_data = is_data;
    ota.len = len;
    memcpy(ota.packet, bytes, len);
    if (!ota.result && !is_data && len == XH_OTA_MANIFEST_SIZE) ota.busy = true;
    return ota.result;
}

void capture_log(const char *format, ...) {}
int64_t esp_timer_get_time(void) { return now; }
void vTaskDelay(unsigned ms) { now += ms * 1000; }
void xh_ble_name(char out[XH_BLE_NAME_MAX + 1])
{
    assert(strlen(desired_name) <= XH_BLE_NAME_MAX);
    strcpy(out, desired_name);
}
xh_operation_t xh_operation(void) { return operation; }
bool power_light_view(const light_patch_t *patch, light_view_t *out)
{
    if (patch) {
        light_target_t before = light.target;
        if (patch->on || !light_patch(&light.target, *patch)) return false;
        if (!light_same(before, light.target)) ++light.version;
    }
    *out = light;
    return true;
}

// Dispatch synchronously except when replaying the CONNECT callback boundary.
static bool defer_host_update, fail_adv_stop;
static struct ble_npl_event *queued_update;
void ble_npl_event_init(struct ble_npl_event *ev, ble_npl_event_fn *fn, void *arg)
{
    assert(handler_count < 2);
    ev->dummy = handler_count++;
    handlers[ev->dummy] = fn;
}
void ble_npl_eventq_put(struct ble_npl_eventq *q, struct ble_npl_event *ev)
{
    if (defer_host_update) {
        assert(!queued_update || queued_update == ev);
        queued_update = ev;
    } else handlers[ev->dummy](ev);
}
struct ble_npl_eventq *nimble_port_get_dflt_eventq(void) { return NULL; }
int ble_npl_callout_init(struct ble_npl_callout *c, struct ble_npl_eventq *q, ble_npl_event_fn *fn, void *arg)
{
    if (fail_callout) { --fail_callout; return BLE_HS_ENOMEM; }
    poll = fn;
    return 0;
}
ble_npl_time_t ble_npl_time_ms_to_ticks32(uint32_t ms) { return ms; }
ble_npl_error_t ble_npl_callout_reset(struct ble_npl_callout *c, ble_npl_time_t t)
{
    if (fail_arm) { --fail_arm; return BLE_NPL_EINVAL; }
    return BLE_NPL_OK;
}
esp_err_t nimble_port_init(void)
{
    ++port_starts;
    if (fail_init) { --fail_init; return ESP_FAIL; }
    return ESP_OK;
}
esp_err_t nimble_port_deinit(void) { ++port_stops; return ESP_OK; }
void ble_hs_sched_reset(int reason)
{
    assert(!reset_reason && reason);
    reset_reason = reason;
    ++reset_requests;
}
void nimble_port_run(void) { ble_hs_cfg.sync_cb(); }
void ble_svc_gap_init(void) {}
void ble_svc_gatt_init(void) {}
void ble_svc_gatt_changed(uint16_t first, uint16_t last)
{
    assert(first == 1 && last == 0xffff);
    ++service_changes;
}
const char *ble_svc_gap_device_name(void) { return gap_name; }
int ble_svc_gap_device_name_set(const char *name)
{
    if (fail_gap_name) return BLE_HS_ENOMEM;
    assert(strlen(name) < sizeof(gap_name));
    strcpy(gap_name, name);
    return 0;
}
int ble_gatts_count_cfg(const struct ble_gatt_svc_def *s)
{
    if (fail_services) { --fail_services; return BLE_HS_ENOMEM; }
    return 0;
}
int ble_gatts_add_svcs(const struct ble_gatt_svc_def *s)
{
    const unsigned read = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC;
    const unsigned write = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_ENC;
    const unsigned notify = BLE_GATT_CHR_F_NOTIFY | BLE_GATT_CHR_F_NOTIFY_INDICATE_ENC;
    const unsigned flags[] = {[IDENTITY] = BLE_GATT_CHR_F_READ, [CONTROL] = read | write,
                              [STATE] = read | notify, [OTA_CONTROL] = read | write,
                              [OTA_DATA] = write, [APP_VERSION] = read, [MANAGEMENT] = read | write,
                              [PAIRING] = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_WRITE};
    unsigned id = IDENTITY;
    for (const struct ble_gatt_chr_def *c = s->characteristics; c->uuid; ++c) {
        assert(id <= PAIRING && c->uuid->type == BLE_UUID_TYPE_128);
        // New characteristics must follow the existing light and CCCD handles.
        assert(BLE_UUID128(c->uuid)->value[12] == id && c->access_cb && c->flags == flags[id]);
        assert(c->min_key_size == (id == IDENTITY || id == PAIRING ? 0 : 16));
        if (id == STATE) *c->val_handle = STATE_HANDLE;
        characteristic[id++] = c;
    }
    assert(id == PAIRING + 1);
    return 0;
}
int ble_hs_synced(void) { return 1; }
int ble_hs_id_infer_auto(int privacy, uint8_t *addr)
{
    if (fail_address) { --fail_address; return BLE_HS_EAGAIN; }
    *addr = 0;
    return 0;
}
int ble_gap_adv_active(void) { return broadcasting; }
int ble_gap_adv_stop(void)
{
    if (fail_adv_stop) return BLE_HS_EBUSY;
    broadcasting = false;
    return 0;
}
int ble_gap_adv_set_fields(const struct ble_hs_adv_fields *f) { return 0; }
int ble_gap_adv_rsp_set_fields(const struct ble_hs_adv_fields *f)
{
    assert(!broadcasting && f->name_is_complete && f->name_len + 2 <= BLE_HS_ADV_MAX_SZ);
    assert(f->name_len == strlen(gap_name) && !memcmp(f->name, gap_name, f->name_len));
    if (fail_scan_name) return BLE_HS_EBUSY;
    memcpy(scan_name, f->name, f->name_len);
    scan_name[f->name_len] = 0;
    ++scan_writes;
    return 0;
}
int ble_gap_adv_start(uint8_t own, const ble_addr_t *addr, int32_t ms,
                      const struct ble_gap_adv_params *params, ble_gap_event_fn *cb, void *arg)
{ broadcasting = true; gap = cb; return 0; }
int ble_gap_security_initiate(uint16_t h) { ++central[h].requests; return 0; }
int ble_gap_terminate(uint16_t h, uint8_t reason) { ++central[h].closes; return 0; }

// Use the last address byte as a stable peer ID, independent of the link table slots.
static ble_addr_t address(unsigned h)
{
    return (ble_addr_t){.type = h == MAC ? BLE_ADDR_RANDOM : BLE_ADDR_PUBLIC, .val = {1, 2, 3, 4, 0xab, h}};
}
int ble_gap_conn_find(uint16_t h, struct ble_gap_conn_desc *d)
{
    *d = (struct ble_gap_conn_desc){.peer_id_addr = address(h), .sec_state = central[h].security};
    return 0;
}
static struct ble_store_value_sec *record(int type, ble_addr_t addr)
{
    unsigned h = addr.val[5];
    assert(h < MAX_HANDLE);
    return type == BLE_STORE_OBJ_TYPE_OUR_SEC ? &central[h].our : &central[h].peer;
}
static int store(int type, const union ble_store_value *v)
{
    *record(type, v->sec.peer_addr) = v->sec; // IDF updates RAM before attempting Flash.
    return (type == fail_write || fail_write == FAIL_BOTH) ? BLE_HS_ESTORE_FAIL : 0;
}
static int fetch(int type, const union ble_store_key *k, union ble_store_value *v)
{
    v->sec = *record(type, k->sec.peer_addr);
    return v->sec.ltk_present ? 0 : BLE_HS_ENOENT;
}
static int erase(int type, const union ble_store_key *k)
{
    *record(type, k->sec.peer_addr) = (struct ble_store_value_sec){0};
    return fail_delete && type == BLE_STORE_OBJ_TYPE_PEER_SEC ? BLE_HS_ESTORE_FAIL : 0;
}
void ble_store_config_init(void)
{
    ble_hs_cfg.store_read_cb = fetch;
    ble_hs_cfg.store_write_cb = store;
    ble_hs_cfg.store_delete_cb = erase;
}
int ble_store_read_our_sec(const struct ble_store_key_sec *k, struct ble_store_value_sec *v)
{ *v = *record(BLE_STORE_OBJ_TYPE_OUR_SEC, k->peer_addr); return v->ltk_present ? 0 : BLE_HS_ENOENT; }
int ble_store_read(int type, const union ble_store_key *key, union ble_store_value *value)
{
    assert(type == BLE_STORE_OBJ_TYPE_PEER_ADDR);
    if (key->rpa_rec.peer_rpa_addr.type != BLE_ADDR_RANDOM) return BLE_HS_ENOENT;
    value->rpa_rec.peer_addr = conflicting_mapping ? address(PHONE) : key->rpa_rec.peer_rpa_addr;
    return 0;
}
int ble_store_read_peer_sec(const struct ble_store_key_sec *k, struct ble_store_value_sec *v)
{
    if (!ble_addr_cmp(&k->peer_addr, BLE_ADDR_ANY)) {
        int idx = k->idx;
        for (int h = 0; h < MAX_HANDLE; ++h) {
            if (!central[h].peer.ltk_present || idx--) continue;
            *v = central[h].peer;
            return 0;
        }
        return BLE_HS_ENOENT;
    }
    *v = *record(BLE_STORE_OBJ_TYPE_PEER_SEC, k->peer_addr);
    return v->ltk_present ? 0 : BLE_HS_ENOENT;
}
int ble_store_util_count(int type, int *count)
{
    *count = 0;
    for (int h = 0; h < MAX_HANDLE; ++h) *count += record(type, address(h))->ltk_present;
    return 0;
}
int ble_store_util_bonded_peers(ble_addr_t *peers, int *count, int max)
{
    if (fail_enumerate) { --fail_enumerate; return BLE_HS_ESTORE_FAIL; }
    *count = 0;
    for (int h = 0; h < MAX_HANDLE; ++h) {
        if (central[h].our.ltk_present) {
            assert(*count < max);
            peers[(*count)++] = address(h);
        }
    }
    return 0;
}
int ble_store_util_delete_peer(const ble_addr_t *addr)
{
    union ble_store_key key = {.sec.peer_addr = *addr};
    int rc = ble_hs_cfg.store_delete_cb(BLE_STORE_OBJ_TYPE_OUR_SEC, &key);
    return rc ? rc : ble_hs_cfg.store_delete_cb(BLE_STORE_OBJ_TYPE_PEER_SEC, &key);
}
int ble_gap_unpair(const ble_addr_t *addr)
{
    assert(!broadcasting);
    ble_addr_t expected = address(addr->val[5]);
    assert(!ble_addr_cmp(addr, &expected));
    if (skip_unpair) return 0;
    ble_store_util_delete_peer(addr);
    return 0; // The SDK may swallow an underlying NVS failure.
}

static uint8_t data[XH_BLE_STATE_BYTES], management_response[240];
static struct os_mbuf packet = {.om_data = data};
int os_mbuf_append(struct os_mbuf *m, const void *src, uint16_t n)
{
    if (m == &packet) {
        assert(n == sizeof(data));
        m->om_len = 0;
    } else if (m->om_data == management_response) {
        assert(m->om_len + n <= sizeof(management_response));
    } else assert(n == XH_OTA_STATUS_SIZE || n < sizeof(app.version));
    memcpy(m->om_data + m->om_len, src, n);
    m->om_len += n;
    return 0;
}
int os_mbuf_copydata(const struct os_mbuf *m, int pos, int len, void *out)
{
    if (pos < 0 || len < 0 || pos + len > OS_MBUF_PKTLEN(m)) return -1;
    memcpy(out, m->om_data + pos, len);
    return 0;
}
struct os_mbuf *ble_hs_mbuf_from_flat(const void *src, uint16_t n)
{ os_mbuf_append(&packet, src, n); return &packet; }
int ble_hs_mbuf_to_flat(const struct os_mbuf *m, void *out, uint16_t n, uint16_t *copied)
{
    unsigned len = OS_MBUF_PKTLEN(m);
    if (len > n) return BLE_HS_EMSGSIZE;
    memcpy(out, m->om_data, len);
    if (copied) *copied = len;
    return 0;
}
int ble_gatts_notify_custom(uint16_t h, uint16_t handle, struct os_mbuf *m)
{
    assert(handle == STATE_HANDLE);
    if (central[h].congested) return BLE_HS_ENOMEM;
    ++central[h].notifications;
    memcpy(central[h].last, m->om_data, sizeof(data));
    return 0;
}

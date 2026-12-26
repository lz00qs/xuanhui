#include "ble-lab.h"

#include <inttypes.h>
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "host/ble_hs.h"
#include "host/ble_store.h"
#include "nimble/nimble_port.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"
#include "settings-policy.h"
#include "scan-diag.h"
#ifdef XH_SCAN_ADV_CONTROL
#include <stdatomic.h>
#include "freertos/semphr.h"
#endif

#if !defined(CONFIG_BT_NIMBLE_ENABLED) || !defined(CONFIG_BT_NIMBLE_SM_SC) || \
    !defined(CONFIG_BT_NIMBLE_NVS_PERSIST) || !defined(CONFIG_ESP_COEX_SW_COEXIST_ENABLE) || \
    defined(CONFIG_BT_NIMBLE_SM_LEGACY) || defined(CONFIG_BT_NIMBLE_SM_SC_DEBUG_KEYS) || \
    defined(CONFIG_BT_NIMBLE_HANDLE_REPEAT_PAIRING_DELETION)
#error "The BLE lab requires persistent LE Secure Connections and Wi-Fi coexistence"
#endif

_Static_assert(CONFIG_BT_NIMBLE_MAX_BONDS == 5, "BLE lab must reserve five bonds");
_Static_assert(CONFIG_BT_CTRL_BLE_MAX_ACT > CONFIG_BT_NIMBLE_MAX_CONNECTIONS,
               "Leave a controller activity for advertising");

#define TAG "xh_ble_lab"
#define XH_LAB_UUID(id) BLE_UUID128_INIT(0x0f, 0x55, 0x11, 0x22, 0x9a, 0x71, 0xc3, 0xb0, \
                                        0x70, 0x4c, 0x8b, 0xa1, id, 0x00, 0xe7, 0x45)

static const char name[] = "XH-BLE-Lab";
static const char identity[] = "XH-HUB-01 LAB";
static const ble_uuid128_t service_uuid = XH_LAB_UUID(0x01);
static const ble_uuid128_t identity_uuid = XH_LAB_UUID(0x02);
static const ble_uuid128_t control_uuid = XH_LAB_UUID(0x03);
static const ble_uuid128_t state_uuid = XH_LAB_UUID(0x04);

// All mutable state below is used only by the NimBLE host after it starts.
static struct { uint16_t handle; bool used, subscribed; } links[CONFIG_BT_NIMBLE_MAX_CONNECTIONS];
static struct ble_npl_event adv_event, state_event;
static struct ble_npl_callout monitor;
static uint8_t address_type;
static bool address_ready;
static uint16_t state_handle;
// Mock light only: on, brightness %, CCT preset, then little-endian write sequence.
static uint8_t state[] = {0, 50, 1, 0, 0, 0, 0};
static uint32_t writes, tx_ok, tx_error, notify_skipped, store_refused;
static int adv_status;

#ifdef XH_SCAN_ADV_CONTROL
static bool ab_paused; // Host task only; covers all advertising restart paths.
static atomic_bool ab_ready, ab_enabled, ab_applied;
static struct ble_npl_event ab_event;
static StaticSemaphore_t ab_storage;
static SemaphoreHandle_t ab_ack;
#endif

void ble_store_config_init(void); // ESP-IDF NimBLE store, as used by bleprph.

static void sample(const char *stage, bool in_host)
{
    multi_heap_info_t internal, dma;
    heap_caps_get_info(&internal, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    heap_caps_get_info(&dma, MALLOC_CAP_INTERNAL | MALLOC_CAP_DMA);
    ESP_LOGI(TAG, "%s internal=%zu/%zu/%zu dma=%zu/%zu/%zu host_hwm=%u",
             stage, internal.total_free_bytes, internal.minimum_free_bytes, internal.largest_free_block,
             dma.total_free_bytes, dma.minimum_free_bytes, dma.largest_free_block,
             in_host ? (unsigned)uxTaskGetStackHighWaterMark(NULL) : 0);
}

static bool sc_bond(const struct ble_gap_conn_desc *desc)
{
    if (!desc->sec_state.encrypted || !desc->sec_state.bonded || desc->sec_state.key_size != 16)
        return false;
    struct ble_store_key_sec key = {.peer_addr = desc->peer_id_addr};
    struct ble_store_value_sec bond;
    return ble_store_read_our_sec(&key, &bond) == 0 && bond.sc && bond.ltk_present && bond.key_size == 16;
}

static int check_access(uint16_t handle)
{
    if (xh_operation() != XH_NORMAL) return BLE_ATT_ERR_INSUFFICIENT_AUTHOR;
    struct ble_gap_conn_desc desc;
    if (ble_gap_conn_find(handle, &desc) || !desc.sec_state.encrypted)
        return BLE_ATT_ERR_INSUFFICIENT_ENC;
    return sc_bond(&desc) ? 0 : BLE_ATT_ERR_INSUFFICIENT_AUTHOR;
}

static int append(struct os_mbuf *out, const void *data, uint16_t len)
{
    return os_mbuf_append(out, data, len) ? BLE_ATT_ERR_INSUFFICIENT_RES : 0;
}

static int read_identity(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)conn; (void)attr; (void)arg;
    return append(ctxt->om, identity, sizeof(identity) - 1);
}

static int read_state(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)attr; (void)arg;
    int rc = check_access(conn);
    return rc ? rc : append(ctxt->om, state, sizeof(state));
}

static int write_control(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)attr; (void)arg;
    int rc = check_access(conn);
    if (rc) return rc;
    uint8_t value[3];
    if (OS_MBUF_PKTLEN(ctxt->om) != sizeof(value) ||
        ble_hs_mbuf_to_flat(ctxt->om, value, sizeof(value), NULL))
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    if (value[0] > 1 || value[1] < 1 || value[1] > 100 || value[2] > 2)
        return BLE_ATT_ERR_VALUE_NOT_ALLOWED;
    for (size_t i = 0; i < sizeof(value); ++i) state[i] = value[i];
    ++writes;
    for (unsigned i = 0; i < sizeof(writes); ++i) state[3 + i] = writes >> (8 * i);
    // Send after the write response, with at most one pending publication.
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &state_event);
    return 0;
}

static const struct ble_gatt_chr_def characteristics[] = {
    {.uuid = &identity_uuid.u, .access_cb = read_identity, .flags = BLE_GATT_CHR_F_READ},
    {.uuid = &control_uuid.u, .access_cb = write_control,
     .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_ENC, .min_key_size = 16},
    {.uuid = &state_uuid.u, .access_cb = read_state, .val_handle = &state_handle,
     .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC | BLE_GATT_CHR_F_NOTIFY |
              BLE_GATT_CHR_F_NOTIFY_INDICATE_ENC, .min_key_size = 16},
    {0},
};

static const struct ble_gatt_svc_def services[] = {
    {.type = BLE_GATT_SVC_TYPE_PRIMARY, .uuid = &service_uuid.u, .characteristics = characteristics},
    {0},
};

static void notify_state(struct ble_npl_event *event)
{
    (void)event;
    bool first = tx_ok == 0 && tx_error == 0;
    for (size_t i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) {
        if (!links[i].used || !links[i].subscribed) continue;
        uint16_t handle = links[i].handle;
        // CCCD may be restored before encryption. Never send on that basis alone.
        if (check_access(handle)) {
            ++notify_skipped;
            continue;
        }
        struct os_mbuf *payload = ble_hs_mbuf_from_flat(state, sizeof(state));
        // The notify API consumes the mbuf even on failure. Success is host TX, not peer receipt.
        if (payload && ble_gatts_notify_custom(handle, state_handle, payload) == 0) ++tx_ok;
        else ++tx_error;
    }
    if (first && (tx_ok || tx_error)) sample("first-notify", true);
}

static int on_gap(struct ble_gap_event *event, void *arg);

static unsigned link_count(void)
{
    unsigned count = 0;
    for (size_t i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) count += links[i].used;
    return count;
}

static void advertise(struct ble_npl_event *event)
{
    (void)event;
    if (!ble_hs_synced() || !address_ready || !state_handle) return;
    bool blocked = xh_operation() != XH_NORMAL || link_count() == CONFIG_BT_NIMBLE_MAX_CONNECTIONS;
#ifdef XH_SCAN_ADV_CONTROL
    blocked |= ab_paused;
#endif
    if (blocked) {
        if (ble_gap_adv_active()) {
            int rc = ble_gap_adv_stop();
            if (rc) ESP_LOGW(TAG, "advertising stop rc=%d", rc);
        }
        return;
    }
    if (ble_gap_adv_active()) return;
    const struct ble_hs_adv_fields data = {
        .flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP,
        .uuids128 = &service_uuid, .num_uuids128 = 1, .uuids128_is_complete = 1,
    };
    const struct ble_hs_adv_fields scan_response = {
        .name = (const uint8_t *)name, .name_len = sizeof(name) - 1, .name_is_complete = 1,
    };
    const struct ble_gap_adv_params params = {
        .conn_mode = BLE_GAP_CONN_MODE_UND, .disc_mode = BLE_GAP_DISC_MODE_GEN,
        .itvl_min = 160, .itvl_max = 192, // 100–120 ms
    };
    int rc = ble_gap_adv_set_fields(&data);
    if (!rc) rc = ble_gap_adv_rsp_set_fields(&scan_response);
    if (!rc) rc = ble_gap_adv_start(address_type, NULL, BLE_HS_FOREVER, &params, on_gap, NULL);
    if (!rc) sample("advertising", true);
    else if (rc != adv_status) ESP_LOGW(TAG, "advertising rc=%d", rc);
    adv_status = rc;
}

#ifdef XH_SCAN_ADV_CONTROL
static void apply_ab_advertising(struct ble_npl_event *event)
{
    (void)event;
    bool enabled = atomic_load(&ab_enabled);
    bool synced = ble_hs_synced() && address_ready && state_handle;
    bool applied = false;
    bool allowed = xh_operation() == XH_NORMAL;
#ifdef XH_SCAN_USB
    allowed = allowed && network_usb_setup(NULL);
#endif
    if (synced && link_count() == 0 && allowed) {
        bool prior = ab_paused;
        ab_paused = !enabled;
        advertise(NULL);
        applied = ble_hs_synced() && (bool)ble_gap_adv_active() == enabled && link_count() == 0;
        if (!applied) {
            ab_paused = prior;
            ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &adv_event);
        }
    }
    ESP_LOGI(TAG, "adv-ab request=%u applied=%u adv=%d links=%u",
             (unsigned)enabled, (unsigned)applied, ble_gap_adv_active(), link_count());
    atomic_store(&ab_applied, applied);
    xSemaphoreGive(ab_ack);
}

esp_err_t ble_lab_ab_set_advertising(bool enabled)
{
    // The token is both permission to submit and completion. If the caller times
    // out, only the host returns the token, preventing a stale acknowledgment.
    if (!atomic_load(&ab_ready) || xSemaphoreTake(ab_ack, 0) != pdTRUE) return ESP_ERR_INVALID_STATE;
    atomic_store(&ab_enabled, enabled);
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &ab_event);
    if (xSemaphoreTake(ab_ack, pdMS_TO_TICKS(2500)) != pdTRUE) return ESP_ERR_TIMEOUT;
    bool applied = atomic_load(&ab_applied);
    xSemaphoreGive(ab_ack);
    return applied ? ESP_OK : ESP_ERR_INVALID_STATE;
}
#endif

static int on_gap(struct ble_gap_event *event, void *arg)
{
    (void)arg;
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (!event->connect.status) {
            size_t slot = 0;
            while (slot < CONFIG_BT_NIMBLE_MAX_CONNECTIONS && links[slot].used) ++slot;
            uint16_t handle = event->connect.conn_handle;
            if (slot == CONFIG_BT_NIMBLE_MAX_CONNECTIONS || xh_operation() != XH_NORMAL) {
                int rc = ble_gap_terminate(handle, BLE_ERR_REM_USER_CONN_TERM);
                if (rc) ESP_LOGW(TAG, "terminate rc=%d", rc);
            } else {
                links[slot].handle = handle;
                links[slot].used = true;
                links[slot].subscribed = false;
                sample("connected", true);
                // Ask for security on connection so a bonded central can restore encryption.
                int rc = ble_gap_security_initiate(handle);
                if (rc) ESP_LOGW(TAG, "security request rc=%d", rc);
            }
        } else ESP_LOGW(TAG, "connect status=%d", event->connect.status);
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        for (size_t i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i)
            if (links[i].used && links[i].handle == event->disconnect.conn.conn_handle) links[i].used = false;
        ESP_LOGI(TAG, "disconnect reason=%d links=%u", event->disconnect.reason, link_count());
        sample("disconnected", true);
        break;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        break;
    case BLE_GAP_EVENT_REPEAT_PAIRING:
        ESP_LOGW(TAG, "repeat pairing refused");
        return BLE_GAP_REPEAT_PAIRING_IGNORE;
    case BLE_GAP_EVENT_ENC_CHANGE: {
        struct ble_gap_conn_desc desc;
        bool found = ble_gap_conn_find(event->enc_change.conn_handle, &desc) == 0;
        ESP_LOGI(TAG, "security status=%d enc=%u bonded=%u sc16=%u", event->enc_change.status,
                 (unsigned)(found && desc.sec_state.encrypted), (unsigned)(found && desc.sec_state.bonded),
                 (unsigned)(found && sc_bond(&desc)));
        sample("security", true);
        return 0;
    }
    case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.attr_handle == state_handle) {
            for (size_t i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i)
                if (links[i].used && links[i].handle == event->subscribe.conn_handle)
                    links[i].subscribed = event->subscribe.cur_notify;
            ESP_LOGI(TAG, "subscription notify=%u reason=%u", event->subscribe.cur_notify,
                     event->subscribe.reason);
            sample("subscription", true);
        }
        return 0;
    default:
        return 0;
    }
    // Do not restart advertising inline from a GAP event.
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &adv_event);
    return 0;
}

static int no_eviction(struct ble_store_status_event *event, void *arg)
{
    (void)event; (void)arg;
    ++store_refused;
    return BLE_HS_ESTORE_CAP;
}

static void on_reset(int reason)
{
    address_ready = false;
#ifdef XH_SCAN_ADV_CONTROL
    atomic_store(&ab_ready, false);
#endif
    for (size_t i = 0; i < CONFIG_BT_NIMBLE_MAX_CONNECTIONS; ++i) links[i].used = false;
    ESP_LOGW(TAG, "host reset reason=%d", reason);
}

static void on_sync(void)
{
    int rc = ble_hs_id_infer_auto(0, &address_type);
    if (rc) {
        ESP_LOGE(TAG, "own address rc=%d", rc);
        return;
    }
    address_ready = true;
#ifdef XH_SCAN_ADV_CONTROL
    atomic_store(&ab_ready, true);
#endif
    sample("host-sync", true);
    ble_npl_eventq_put(nimble_port_get_dflt_eventq(), &adv_event);
}

static void monitor_host(struct ble_npl_event *event)
{
    (void)event;
    advertise(NULL);
    sample("monitor", true);
    ESP_LOGI(TAG, "op=%d sync=%d adv=%d links=%u writes=%" PRIu32 " tx_ok=%" PRIu32
             " tx_error=%" PRIu32 " tx_skip=%" PRIu32 " store_refused=%" PRIu32,
             (int)xh_operation(), ble_hs_synced(), ble_gap_adv_active(), link_count(), writes,
             tx_ok, tx_error, notify_skipped, store_refused);
    int rc = ble_npl_callout_reset(&monitor, ble_npl_time_ms_to_ticks32(10000));
    if (rc) ESP_LOGW(TAG, "monitor timer rc=%d", rc);
}

static void host(void *unused)
{
    (void)unused;
    ble_npl_callout_init(&monitor, nimble_port_get_dflt_eventq(), monitor_host, NULL);
    monitor_host(NULL);
    nimble_port_run();
    vTaskDelete(NULL);
}

void ble_lab_start(void)
{
    ESP_LOGI(TAG, "profile=%s connections=%d activities=%d", XH_BLE_LAB_PROFILE,
             CONFIG_BT_NIMBLE_MAX_CONNECTIONS, CONFIG_BT_CTRL_BLE_MAX_ACT);
    sample("before-init", false);
    esp_err_t err = nimble_port_init();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "init failed: %s; BLE unavailable", esp_err_to_name(err));
        return;
    }
    sample("after-init", false);
    ble_store_config_init();
    ble_hs_cfg.store_status_cb = no_eviction;
    ble_hs_cfg.reset_cb = on_reset;
    ble_hs_cfg.sync_cb = on_sync;
    // Just Works LESC for lab use, not MITM protection or a production access policy.
    ble_hs_cfg.sm_io_cap = BLE_HS_IO_NO_INPUT_OUTPUT;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_mitm = 0;
    ble_hs_cfg.sm_sc = 1;
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ID;
    ble_svc_gap_init();
    ble_svc_gatt_init();
    int rc = ble_svc_gap_device_name_set(name);
    if (!rc) rc = ble_gatts_count_cfg(services);
    if (!rc) rc = ble_gatts_add_svcs(services);
    if (rc) ESP_LOGE(TAG, "GATT init rc=%d; BLE unavailable", rc);
    else {
        ble_npl_event_init(&adv_event, advertise, NULL);
        ble_npl_event_init(&state_event, notify_state, NULL);
#ifdef XH_SCAN_ADV_CONTROL
        ble_npl_event_init(&ab_event, apply_ab_advertising, NULL);
        ab_ack = xSemaphoreCreateBinaryStatic(&ab_storage);
        xSemaphoreGive(ab_ack);
#endif
        if (xTaskCreate(host, "xh_nimble", CONFIG_BT_NIMBLE_HOST_TASK_STACK_SIZE,
                        NULL, configMAX_PRIORITIES - 4, NULL) == pdPASS) return;
        ESP_LOGE(TAG, "host task allocation failed; BLE unavailable");
    }
    err = nimble_port_deinit();
    if (err != ESP_OK) ESP_LOGW(TAG, "init cleanup failed: %s", esp_err_to_name(err));
}

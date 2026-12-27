#include "ble-ota.h"
#include <stdatomic.h>
#include <string.h>
#include "ota-internal.h"
#include "ota-verify.h"
#include "settings-policy.h"
#include "xuanhui-hub.h"
#include "esp_heap_caps.h"
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"

enum { IDLE, STARTING, RECEIVING, VERIFYING, ACCEPTED, FAILED };
enum { OK, CANCELLED, TIMEOUT, SIGNATURE, BUSY, HEADER, WRITE, INTEGRITY, BOOT, MEMORY };
enum { COMMIT = 2, CANCEL };
enum { ATT_BUSY = 0x81, ATT_POSITION, ATT_PAYLOAD, ATT_RESOURCES };
#ifdef XH_APP_TEST
#define XH_OTA_BOARD 2
#elif defined(XH_DEV_BOARD)
#define XH_OTA_BOARD 1
#else
#define XH_OTA_BOARD 0
#endif

typedef struct {
    unsigned length;  // zero marks an explicit commit
    uint8_t bytes[XH_OTA_PACKET_SIZE - 4];
} block_t;

// Host owns the session and queue lifetime. The worker consumes an immutable
// manifest and publishes its last result before the host can free the queue.
static QueueHandle_t queue;
static uint16_t owner;
static uint32_t total, queued;
static uint8_t manifest[XH_OTA_MANIFEST_SIZE];
static bool committed;
static atomic_bool cancel, finished;
static atomic_uint state, processed, worker_stack;

bool xh_ble_ota_busy(void)
{
    if (queue && atomic_load(&finished)) {
        vQueueDelete(queue);
        queue = NULL;
    }
    return queue != NULL;
}

void xh_ble_ota_reset(void)
{
    if (queue && !committed) atomic_store(&cancel, true);
}

void xh_ble_ota_disconnect(uint16_t conn)
{
    if (conn == owner) xh_ble_ota_reset();
}

void xh_ble_ota_status(uint8_t out[XH_OTA_STATUS_SIZE])
{
    const esp_partition_t *running = esp_ota_get_running_partition();
    esp_ota_img_states_t validity;
    unsigned status = atomic_load(&state);
    out[0] = 1;
    out[1] = status & 0xff;
    out[2] = status >> 8;
    out[3] = running->subtype;
    uint32_t metrics[] = {atomic_load(&processed), total, esp_get_free_heap_size(),
                          esp_get_minimum_free_heap_size(), heap_caps_get_largest_free_block(MALLOC_CAP_8BIT),
                          atomic_load(&worker_stack)};
    memcpy(out + 4, metrics, sizeof(metrics));
    memcpy(out + 28, esp_app_get_description()->app_elf_sha256, 32);
    out[60] = esp_ota_get_state_partition(running, &validity) == ESP_OK && validity == ESP_OTA_IMG_VALID;
    out[61] = XH_OTA_BOARD;
    out[62] = 2 | (xh_developer_enabled() ? 1 : 0);
    out[63] = 0;
}

static unsigned receive_image(const esp_partition_t *target, psa_hash_operation_t *hash)
{
    esp_ota_handle_t handle = 0;
    bool writing = false;
    ota_header_t header;
    uint32_t received = 0;
    unsigned err = OK;
    int64_t start = esp_timer_get_time(), last = start;
    if (psa_hash_setup(hash, PSA_ALG_SHA_256) != PSA_SUCCESS) return MEMORY;
    atomic_store(&worker_stack, uxTaskGetStackHighWaterMark(NULL));
    atomic_store(&state, RECEIVING);
    for (;;) {
        block_t block;
        if (atomic_load(&cancel)) { err = CANCELLED; break; }
        int64_t now = esp_timer_get_time();
        if (now - last >= 20000000 || now - start >= XH_OTA_RECEIVE_US) { err = TIMEOUT; break; }
        if (!xQueueReceive(queue, &block, pdMS_TO_TICKS(200))) continue;
        last = esp_timer_get_time();
        if (!block.length) {
            if (!writing || received != total) { err = INTEGRITY; break; }
            atomic_store(&state, VERIFYING);
            if (!xh_ota_digest_valid(hash, manifest)) { err = INTEGRITY; break; }
            if (manifest[0] == XH_OTA_UNSIGNED && !xh_developer_enabled()) { err = SIGNATURE; break; }
            if (esp_ota_end(handle) != ESP_OK) return INTEGRITY;
            return esp_ota_set_boot_partition(target) == ESP_OK ? OK : BOOT;
        }
        if (block.length > total - received ||
            psa_hash_update(hash, block.bytes, block.length) != PSA_SUCCESS) { err = INTEGRITY; break; }
        unsigned skip = 0;
        // The ESP descriptor crosses ATT frames. Do not erase even one
        // sector until the complete chip, project and build type match.
        if (!writing) {
            skip = sizeof(header) - received;
            if (skip > block.length) skip = block.length;
            memcpy((uint8_t *)&header + received, block.bytes, skip);
            if (received + skip == sizeof(header)) {
                if (!xh_ota_header_valid(&header)) return HEADER;
                if (esp_ota_begin(target, OTA_WITH_SEQUENTIAL_WRITES, &handle) != ESP_OK) return WRITE;
                writing = true;
                if (esp_ota_write(handle, &header, sizeof(header)) != ESP_OK) { err = WRITE; break; }
            }
        }
        if (skip < block.length && esp_ota_write(handle, block.bytes + skip, block.length - skip) != ESP_OK) {
            err = WRITE;
            break;
        }
        received += block.length;
        atomic_store(&processed, received);
        if (received == total || (received >> 14) != ((received - block.length) >> 14))
            atomic_store(&worker_stack, uxTaskGetStackHighWaterMark(NULL));
    }
    if (writing) esp_ota_abort(handle);
    return err;
}

static void worker(void *arg)
{
    const esp_partition_t *target = arg;
    unsigned err = SIGNATURE;
    bool claimed = false;
    // Verify the dedicated Ed25519 key before changing the lamp or erasing.
    if (manifest[0] == XH_OTA_UNSIGNED ? xh_developer_enabled() : xh_ota_signature_valid(manifest)) {
        if (atomic_load(&cancel)) err = CANCELLED;
        else if (!(claimed = network_claim_ota()) || xh_ota_prepare() != ESP_OK) err = BUSY;
        else {
            psa_hash_operation_t hash = PSA_HASH_OPERATION_INIT;
            err = receive_image(target, &hash);
            psa_hash_abort(&hash);
        }
    }
    atomic_store(&worker_stack, uxTaskGetStackHighWaterMark(NULL));
    if (!err) {
        atomic_store(&state, ACCEPTED);
        // Keep XH_UPDATING until reboot, even when the final ACK was lost.
        vTaskDelay(pdMS_TO_TICKS(1800));
        esp_restart();
    }
    if (claimed) xh_ota_failed();
    atomic_store(&state, FAILED | (err << 8));
    atomic_store(&finished, true);
    vTaskDelete(NULL);
}

static int start(uint16_t conn, const uint8_t *packet, unsigned len)
{
    if (xh_ble_ota_busy() || xh_operation() != XH_NORMAL) return ATT_BUSY;
    esp_ota_img_states_t current;
    if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &current) == ESP_OK &&
        current == ESP_OTA_IMG_PENDING_VERIFY) return ATT_BUSY;
    const esp_partition_t *target = esp_ota_get_next_update_partition(NULL);
    uint32_t size = xh_ota_u32(packet + 1);
    if (!target || size < sizeof(ota_header_t) || size > target->size) return ATT_PAYLOAD;
    queue = xQueueCreate(4, sizeof(block_t));
    if (!queue) return ATT_RESOURCES;
    owner = conn;
    committed = false;
    queued = 0;
    total = size;
    memcpy(manifest, packet, len);
    atomic_store(&finished, false);
    atomic_store(&cancel, false);
    atomic_store(&processed, 0);
    atomic_store(&worker_stack, 0);
    atomic_store(&state, STARTING);
    if (xTaskCreate(worker, "xh_ble_ota", 7168, (void *)target, 5, NULL) != pdPASS) {
        vQueueDelete(queue);
        queue = NULL;
        atomic_store(&state, FAILED | (MEMORY << 8));
        return ATT_RESOURCES;
    }
    return 0;
}

int xh_ble_ota_write(uint16_t conn, bool data, const uint8_t *packet, unsigned len)
{
    if (!len || len > XH_OTA_PACKET_SIZE) return ATT_PAYLOAD;
    if (!data && packet[0] == XH_OTA_SIGNED)
        return len == sizeof(manifest) ? start(conn, packet, len) : ATT_PAYLOAD;
    if (!data && packet[0] == XH_OTA_UNSIGNED && len != 1) {
        if (len != XH_OTA_PREFIX_SIZE || !xh_developer_enabled()) return ATT_PAYLOAD;
        return start(conn, packet, len);
    }
    if (!xh_ble_ota_busy() || conn != owner || committed || atomic_load(&cancel)) return ATT_BUSY;
    if (!data && len == 1 && packet[0] == CANCEL) {
        atomic_store(&cancel, true);
        return 0;
    }
    if (atomic_load(&state) != RECEIVING) return ATT_BUSY;
    block_t block = {0};
    if (data) {
        if (len <= 4 || xh_ota_u32(packet) != queued || len - 4 > total - queued) return ATT_POSITION;
        block.length = len - 4;
        memcpy(block.bytes, packet + 4, block.length);
    } else if (len != 1 || packet[0] != COMMIT || queued != total) return ATT_PAYLOAD;
    // Acknowledgement means enqueued. Status reports worker progress.
    if (!xQueueSend(queue, &block, pdMS_TO_TICKS(250))) return ATT_RESOURCES;
    queued += block.length;
    if (!data) committed = true;
    return 0;
}

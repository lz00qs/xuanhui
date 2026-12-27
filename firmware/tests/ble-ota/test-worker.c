// Host-only worker test. A queue receive lets the simulated central submit
// one ATT request, then resumes the unmodified worker. No threads or Flash.
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sodium.h>
#include "ble-ota.h"
#include "ota-internal.h"
#include "xuanhui-hub.h"
#include "settings-policy.h"
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "freertos/queue.h"
#include "freertos/task.h"

enum { OWNER = 7, OTHER = 3, COMMIT = 2, CANCEL = 3, HANDLE = 42 };
enum { STARTING = 1, RECEIVING, VERIFYING, ACCEPTED, FAILED };
enum trial { BAD_SIG, PREPARE_FAIL, WRONG_CHIP, WRONG_PROJECT, WRONG_BUILD, BAD_VERSION,
             STOP, DROP, RESET, STALL, WRITE_FAIL, DAMAGED, END_FAIL, BOOT_FAIL, COMPLETE };
#ifdef XH_APP_TEST
enum { DEV = 2 };
#elif defined(XH_DEV_BOARD)
enum { DEV = 1 };
#else
enum { DEV = 0 };
#endif

uint8_t xh_ota_public_key[32];
static bool developer, raw;
bool xh_developer_enabled(void) { return developer; }
static const esp_app_desc_t running = {.project_name = "xuanhui-hub", .app_elf_sha256 = {9, 8, 7}};
static const esp_partition_t active = {.subtype = 0x10}, spare = {.subtype = 0x11, .size = 1740800};
static esp_ota_img_states_t validity = ESP_OTA_IMG_VALID;
static uint8_t image[16427], manifest[XH_OTA_MANIFEST_SIZE];
static struct {
    enum trial test;
    void (*worker)(void *);
    void *arg, *out;
    size_t block_size;
    int64_t now;
    uint32_t sent, written;
    unsigned claims, begins, aborts, ends, boots;
    bool sent_block, delayed, no_queue, no_task, full;
} sim;

const esp_app_desc_t *esp_app_get_description(void) { return &running; }
const esp_partition_t *esp_ota_get_running_partition(void) { return &active; }
const esp_partition_t *esp_ota_get_next_update_partition(const esp_partition_t *start)
{ assert(!start); return &spare; }
esp_err_t esp_ota_get_state_partition(const esp_partition_t *p, esp_ota_img_states_t *out)
{ assert(p == &active); *out = validity; return ESP_OK; }
int64_t esp_timer_get_time(void) { return sim.now; }
bool network_claim_ota(void) { ++sim.claims; return xh_claim(XH_UPDATING); }
esp_err_t pd_wait_request_idle(void) { return ESP_OK; }
esp_err_t settings_wait_ota(unsigned gen)
{ assert(gen == xh_ota_generation()); return sim.test == PREPARE_FAIL ? ESP_FAIL : ESP_OK; }
esp_err_t power_wait_idle(unsigned gen) { assert(gen == xh_ota_generation()); return ESP_OK; }
esp_err_t web_error(httpd_req_t *req, const char *code, const char *zh, const char *en)
{ (void)req; (void)code; (void)zh; (void)en; abort(); }

static uint32_t read32(const uint8_t *bytes)
{
    uint32_t n;
    memcpy(&n, bytes, sizeof(n));
    return n;
}

static uint32_t inspect(unsigned phase, unsigned err)
{
    uint8_t s[XH_OTA_STATUS_SIZE];
    xh_ble_ota_status(s);
    assert(s[0] == 1 && s[1] == phase && s[2] == err && s[3] == active.subtype);
    assert(read32(s + 8) == sizeof(image));
    assert(!memcmp(s + 28, running.app_elf_sha256, 32) && s[60] && s[61] == DEV);
    assert(s[62] == (2 | developer) && !s[63]);
    return read32(s + 4);
}

esp_err_t esp_ota_begin(const esp_partition_t *p, size_t size, esp_ota_handle_t *handle)
{
    assert(p == &spare && size == OTA_WITH_SEQUENTIAL_WRITES && xh_operation() == XH_UPDATING);
    assert(sim.sent >= sizeof(ota_header_t) && !sim.begins);
    ++sim.begins;
    *handle = HANDLE;
    return ESP_OK;
}
esp_err_t esp_ota_write(esp_ota_handle_t h, const void *src, size_t len)
{
    assert(h == HANDLE && sim.begins && sim.written + len <= sim.sent);
    assert(!memcmp(src, image + sim.written, len));
    if (sim.test == WRITE_FAIL && sim.written) return ESP_FAIL;
    sim.written += len;
    return ESP_OK;
}
esp_err_t esp_ota_abort(esp_ota_handle_t h)
{ assert(h == HANDLE && !sim.ends); ++sim.aborts; return ESP_OK; }
esp_err_t esp_ota_end(esp_ota_handle_t h)
{
    assert(h == HANDLE && sim.written == sizeof(image) && inspect(VERIFYING, 0) == sizeof(image));
    ++sim.ends;
    return sim.test == END_FAIL ? ESP_FAIL : ESP_OK;
}
esp_err_t esp_ota_set_boot_partition(const esp_partition_t *p)
{
    assert(p == &spare && sim.ends == 1 && !sim.aborts);
    ++sim.boots;
    return sim.test == BOOT_FAIL ? ESP_FAIL : ESP_OK;
}
void vTaskDelay(unsigned ms) { assert(ms && sim.boots == 1); sim.delayed = true; }
_Noreturn void esp_restart(void)
{
    assert(sim.test == COMPLETE && sim.delayed && sim.boots == 1 && xh_operation() == XH_UPDATING);
    assert(inspect(ACCEPTED, 0) == sizeof(image));
    printf("PASS BLE OTA worker (%s, %s)\n", DEV == 2 ? "App test" : DEV ? "CH340" : "default",
           raw ? "BIN" : "signed");
    exit(0);
}

int defer_worker(void (*task)(void *), void *arg)
{
    if (sim.no_task) return 0;
    sim.worker = task;
    sim.arg = arg;
    return pdPASS;
}
QueueHandle_t xQueueCreate(unsigned slots, size_t size)
{
    assert(slots && size);
    if (sim.no_queue) return NULL;
    sim.block_size = size;
    return &sim;
}
void vQueueDelete(QueueHandle_t q) { assert(q == &sim); sim.block_size = 0; }
int xQueueSend(QueueHandle_t q, const void *block, unsigned ticks)
{
    assert(q == &sim && ticks && sim.out && !sim.sent_block && sim.block_size);
    if (sim.full) return 0;
    memcpy(sim.out, block, sim.block_size);
    sim.sent_block = true;
    return 1;
}

static int command(uint8_t opcode) { return xh_ble_ota_write(OWNER, false, &opcode, 1); }

int xQueueReceive(QueueHandle_t q, void *out, unsigned ticks)
{
    assert(q == &sim && ticks && xh_operation() == XH_UPDATING);
    assert(inspect(RECEIVING, 0) == sim.sent);
    if (sim.sent >= sizeof(ota_header_t)) {
        assert(sim.begins && sim.written == sim.sent);
        switch (sim.test) {
        case STOP: assert(!command(CANCEL)); return 0;
        case DROP: xh_ble_ota_disconnect(OWNER); return 0;
        case RESET: xh_ble_ota_reset(); return 0;
        case STALL: sim.now += 20000000; return 0;
        default: break;
        }
    } else assert(!sim.begins);
    sim.out = out;
    sim.sent_block = false;
    if (sim.sent == sizeof(image)) {
        assert(!command(COMMIT) && command(COMMIT) == 0x81);
        xh_ble_ota_disconnect(OWNER); // Lost reply must not undo a queued commit.
    } else {
        uint8_t packet[XH_OTA_PACKET_SIZE];
        unsigned n = sizeof(image) - sim.sent;
        if (n > sizeof(packet) - 4) n = sizeof(packet) - 4;
        memcpy(packet, &sim.sent, 4);
        memcpy(packet + 4, image + sim.sent, n);
        if (!sim.sent) {
            xh_ble_ota_disconnect(OTHER);
            assert(command(COMMIT) == 0x83);
            assert(xh_ble_ota_write(OTHER, true, packet, n + 4) == 0x81);
            packet[0] = 1;
            assert(xh_ble_ota_write(OWNER, true, packet, n + 4) == 0x82);
            packet[0] = 0;
            sim.full = true;
            assert(xh_ble_ota_write(OWNER, true, packet, n + 4) == 0x84);
            sim.full = false; // A refused enqueue must not advance the offset.
        }
        assert(!xh_ble_ota_write(OWNER, true, packet, n + 4));
        assert(xh_ble_ota_write(OWNER, true, packet, n + 4) == 0x82);
        assert(inspect(RECEIVING, 0) == sim.sent); // Queued bytes are not processed yet.
        sim.sent += n;
    }
    assert(sim.sent_block);
    sim.out = NULL;
    return 1;
}

static void run(enum trial test, unsigned error)
{
    memset(&sim, 0, sizeof(sim));
    sim.test = test;
    ota_header_t header = {.image = {.magic = ESP_IMAGE_HEADER_MAGIC, .chip_id = ESP_CHIP_ID_ESP32C3},
                           .app = {.magic_word = ESP_APP_DESC_MAGIC_WORD, .project_name = "xuanhui-hub"}};
    const char *const versions[] = {"1.2.3", "1.2.3-dev-no-pd", "1.2.3-app-test-b"};
    for (unsigned i = 0; i < 3; ++i) {
        strcpy(header.app.version, versions[i]);
        assert(xh_ota_header_valid(&header) == (i == DEV));
    }
    strcpy(header.app.version, versions[test == WRONG_BUILD ? (DEV + 1) % 3 : DEV]);
    if (test == WRONG_CHIP) header.image.chip_id = ESP_CHIP_ID_ESP32;
    if (test == WRONG_PROJECT) strcpy(header.app.project_name, "xuanhui-ble-lab");
    if (test == BAD_VERSION) header.app.version[0] = 'v';
    memcpy(image, &header, sizeof(header));
    for (size_t i = sizeof(header); i < sizeof(image); ++i) image[i] = i % 251;
    uint8_t secret[crypto_sign_ed25519_SECRETKEYBYTES];
    assert(!crypto_sign_ed25519_keypair(xh_ota_public_key, secret));
    uint32_t size = sizeof(image);
    manifest[0] = 1;
    memcpy(manifest + 1, &size, 4);
    assert(!crypto_hash_sha256(manifest + 5, image, size));
    assert(!crypto_sign_ed25519_detached(manifest + 37, NULL, manifest, 37, secret));
    sodium_memzero(secret, sizeof(secret));
    if (test == BAD_SIG) manifest[100] ^= 1;
    if (test == DAMAGED) image[size - 1] ^= 1;
    developer = false;
    manifest[0] = 2;
    assert(xh_ble_ota_write(OWNER, false, manifest, 37) == 0x83);
    developer = raw || test == BAD_SIG; // A rejected signature can never fall back to a raw image.
    assert(xh_ble_ota_write(OWNER, false, manifest, sizeof(manifest)) == 0x83);
    manifest[0] = 1;
    assert(xh_ble_ota_write(OWNER, false, manifest, 37) == 0x83);
    if (raw) manifest[0] = 2;
    unsigned length = raw ? 37 : sizeof(manifest);

    validity = ESP_OTA_IMG_PENDING_VERIFY;
    assert(xh_ble_ota_write(OWNER, false, manifest, length) == 0x81);
    validity = ESP_OTA_IMG_VALID;
    assert(xh_ble_ota_write(OWNER, false, manifest, length - 1) == 0x83);
    if (test == COMPLETE) {
        sim.no_queue = true;
        assert(xh_ble_ota_write(OWNER, false, manifest, length) == 0x84);
        sim.no_queue = false;
        sim.no_task = true;
        assert(xh_ble_ota_write(OWNER, false, manifest, length) == 0x84);
        assert(!inspect(FAILED, 9) && !xh_ble_ota_busy() && !sim.block_size && !sim.claims);
        sim.no_task = false;
    }
    assert(!xh_ble_ota_write(OWNER, false, manifest, length));
    assert(xh_ble_ota_busy() && !inspect(STARTING, 0) && sim.worker);
    assert(xh_ble_ota_write(OWNER, false, manifest, length) == 0x81);
    sim.worker(sim.arg);
    // Only COMPLETE may restart. Every failure must release the operation and queue.
    assert(test != COMPLETE && !xh_ble_ota_busy() && !sim.block_size && xh_operation() == XH_NORMAL);
    inspect(FAILED, error);
    assert(sim.claims == (test != BAD_SIG));
    assert(sim.begins == (test >= STOP));
    assert(sim.aborts == (test >= STOP && test <= DAMAGED));
    assert(sim.ends == (test >= END_FAIL));
    assert(sim.boots == (test == BOOT_FAIL));
}

int main(int argc, char **argv)
{
    assert(sodium_init() >= 0);
    raw = argc > 1;
    if (!raw) run(BAD_SIG, 3);
    run(PREPARE_FAIL, 4);
    run(WRONG_CHIP, 5);
    run(WRONG_PROJECT, 5);
    run(WRONG_BUILD, 5);
    run(BAD_VERSION, 5);
    run(STOP, 1);
    run(DROP, 1);
    run(RESET, 1);
    run(STALL, 2);
    run(WRITE_FAIL, 6);
    run(DAMAGED, 7);
    run(END_FAIL, 7);
    run(BOOT_FAIL, 8);
    run(COMPLETE, 0);
    return 1;
}

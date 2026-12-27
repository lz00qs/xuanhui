// Exercise the production LAN upload handler with a disposable signing key.
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sodium.h>
#include "xuanhui-hub.h"
#include "ota-internal.h"
#include "settings-policy.h"
#include "esp_ota_ops.h"

enum { SIZE = 5613, PREFIX = 101 };
static const esp_partition_t slot = {.size = SIZE};
static const esp_app_desc_t running = {.project_name = "xuanhui-hub"};
static uint8_t package[PREFIX + SIZE];
static uint8_t *const image = package + PREFIX;
uint8_t xh_ota_public_key[32];
static bool developer, aborted, booted;
static size_t written;
static int64_t clock_us, step_us;
int64_t esp_timer_get_time(void) {
    clock_us += step_us;
    return clock_us;
}

const esp_app_desc_t *esp_app_get_description(void) { return &running; }
const esp_partition_t *esp_ota_get_next_update_partition(const esp_partition_t *p) { return &slot; }
bool xh_developer_enabled(void) { return developer; }
bool network_claim_ota(void) { return xh_claim(XH_UPDATING); }
esp_err_t pd_wait_request_idle(void) { return ESP_OK; }
esp_err_t power_wait_idle(unsigned gen) { return ESP_OK; }
esp_err_t settings_wait_ota(unsigned gen) { return ESP_OK; }
_Noreturn void esp_restart(void) { abort(); }
esp_err_t web_error(httpd_req_t *r, const char *code, const char *zh, const char *en)
{ return atoi(code); }
esp_err_t esp_ota_begin(const esp_partition_t *p, size_t size, esp_ota_handle_t *h)
{
    assert(p == &slot && size == OTA_WITH_SEQUENTIAL_WRITES && xh_operation() == XH_UPDATING);
    *h = 42;
    return ESP_OK;
}
esp_err_t esp_ota_write(esp_ota_handle_t h, const void *data, size_t size)
{
    assert(h == 42 && written + size <= SIZE && !memcmp(data, image + written, size));
    written += size;
    return ESP_OK;
}
esp_err_t esp_ota_abort(esp_ota_handle_t h) { aborted = true; return ESP_OK; }
esp_err_t esp_ota_end(esp_ota_handle_t h) { assert(written == SIZE); return ESP_OK; }
esp_err_t esp_ota_set_boot_partition(const esp_partition_t *p) { booted = true; return ESP_OK; }

static void upload(const uint8_t *data, size_t size, size_t available, int expected)
{
    written = 0;
    aborted = false;
    httpd_req_t req = {.data = data, .content_len = size, .left = available};
    assert(ota_upload(&req) == expected);
    assert(booted == (expected == ESP_OK));
    assert(xh_operation() == (booted ? XH_UPDATING : XH_NORMAL));
    assert(aborted == (!booted && written != 0));
}

int main(int argc, char **argv)
{
    ota_header_t header = {.image = {.magic = ESP_IMAGE_HEADER_MAGIC, .chip_id = ESP_CHIP_ID_ESP32C3},
                           .app = {.magic_word = ESP_APP_DESC_MAGIC_WORD, .project_name = "xuanhui-hub"}};
#ifdef XH_LOAD_BENCH
    strcpy(header.app.version, "load-bench-7");
    memcpy(image, &header, sizeof(header));
    upload(image, SIZE, SIZE, ESP_OK);
    puts("PASS LAN OTA legacy bench");
#else
    assert(sodium_init() >= 0);
#ifdef XH_APP_TEST
    const char *version = "1.2.3-app-test-a", *other = "1.2.3";
#elif defined(XH_DEV_BOARD)
    const char *version = "1.2.3-dev-no-pd", *other = "1.2.3";
#else
    const char *version = "1.2.3", *other = "1.2.3-dev-no-pd";
#endif
    strcpy(header.app.version, version);
    memcpy(image, &header, sizeof(header));
    uint8_t secret[crypto_sign_ed25519_SECRETKEYBYTES];
    assert(!crypto_sign_ed25519_keypair(xh_ota_public_key, secret));
    package[0] = 1;
    uint32_t size = SIZE;
    memcpy(package + 1, &size, 4);
    assert(!crypto_hash_sha256(package + 5, image, SIZE));
    assert(!crypto_sign_ed25519_detached(package + 37, NULL, package, 37, secret));
    sodium_memzero(secret, sizeof(secret));

    upload(image, SIZE, SIZE, 403);
    upload(package, sizeof(package) + 1, 0, 413);
    upload(package, sizeof(package) - 1, sizeof(package) - 1, 400);
    upload(package, sizeof(package), 99, 408);
    upload(package, sizeof(package), 2712, 408);
    assert(aborted);
    // Artificial slow clock with continual progress. A late upload must
    // not monopolize the owner or switch the boot slot.
    step_us = 5000000;
    upload(package, sizeof(package), sizeof(package), 408);
    assert(aborted && written < SIZE);
    step_us = 120000000;
    upload(package, sizeof(package), sizeof(package), 408);
    assert(!written);
    step_us = 0;
    developer = true;
    package[100] ^= 1;
    upload(package, sizeof(package), sizeof(package), 400);
    assert(!written);
    package[100] ^= 1;
    package[0] = 2;
    upload(package, sizeof(package), sizeof(package), 413);
    upload(package, SIZE, SIZE, 400);
    package[0] = 1;
    image[SIZE - 1] ^= 1;
    upload(package, sizeof(package), sizeof(package), 400);
    assert(written == SIZE && aborted);
    image[SIZE - 1] ^= 1;
    strcpy((char *)image + 48, other);
    upload(image, SIZE, SIZE, 400);
    upload(package, sizeof(package), sizeof(package), 400);
    assert(!written);
    memcpy(image, &header, sizeof(header));
    image[80] ^= 1;
    upload(image, SIZE, SIZE, 400);
    image[80] ^= 1;
    image[12] ^= 1;
    upload(image, SIZE, SIZE, 400);
    image[12] ^= 1;
    developer = argc > 1;
    if (developer) upload(image, SIZE, SIZE, ESP_OK);
    else upload(package, sizeof(package), sizeof(package), ESP_OK);
    printf("PASS LAN OTA (%s, %s)\n", version, developer ? "BIN" : "signed");
#endif
}

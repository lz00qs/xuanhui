#include <string.h>
#include "xuanhui-hub.h"
#include "pd.h"
#include "power.h"
#include "settings.h"
#include "ota-internal.h"
#ifdef XH_BLE_CONTROL
#include "ota-verify.h"
#endif
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "esp_timer.h"

static esp_timer_handle_t reboot_timer;
static bool restarting;

static void reboot(void *arg)
{
    esp_restart();
}

static bool valid_version(const esp_app_desc_t *app)
{
#ifdef XH_BLE_CONTROL
    // All three board families share their ESP project name.
    // Bind both transports and both file formats to the running board type.
    const char *v = app->version;
    if (!memchr(v, 0, sizeof(app->version))) return false;
    for (int i = 0; i < 3; ++i) {
        size_t n = strspn(v, "0123456789");
        if (!n || (n > 1 && *v == '0')) return false;
        v += n;
        if (i < 2 && *v++ != '.') return false;
    }
#ifdef XH_APP_TEST
    return !strcmp(v, "-app-test-a") || !strcmp(v, "-app-test-b") || !strcmp(v, "-app-test-r");
#elif defined(XH_DEV_BOARD)
    return !strcmp(v, "-dev-no-pd");
#else
    return !*v;
#endif
#else
    // Bench builds retain the original LAN-only test labels.
    for (size_t i = 0; i < sizeof(app->version); ++i) {
        char c = app->version[i];
        if (!c) return i > 0;
        if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) continue;
        if (!i || (c != '.' && c != '-' && c != '+')) return false;
    }
    return false;
#endif
}

bool xh_ota_header_valid(const ota_header_t *header)
{
    return header->image.magic == ESP_IMAGE_HEADER_MAGIC &&
           header->image.chip_id == CONFIG_IDF_FIRMWARE_CHIP_ID &&
           header->app.magic_word == ESP_APP_DESC_MAGIC_WORD && valid_version(&header->app) &&
           !strncmp(header->app.project_name, esp_app_get_description()->project_name,
                    sizeof(header->app.project_name));
}

esp_err_t xh_ota_prepare(void)
{
    unsigned generation = xh_ota_generation();
    if (pd_wait_request_idle() != ESP_OK || power_wait_idle(generation) != ESP_OK)
        return ESP_ERR_INVALID_STATE;
    if (settings_wait_ota(generation) != ESP_OK) return ESP_FAIL;
    return power_wait_idle(generation) == ESP_OK ? ESP_OK : ESP_ERR_INVALID_STATE;
}

// HTTPD's socket timeout bounds each read, not the entire upload. Include
// both the fragmented header and the final read in one absolute deadline.
static int receive_before(httpd_req_t *req, char *dst, size_t len, int64_t deadline)
{
    if (esp_timer_get_time() >= deadline) return 0;
    int n = httpd_req_recv(req, dst, len);
    return esp_timer_get_time() < deadline ? n : 0;
}

// Keep the receive buffer and streaming hash off the Ed25519 verification stack.
static __attribute__((noinline)) esp_err_t install_update(
    httpd_req_t *req, const esp_partition_t *target, const ota_header_t *header,
    const uint8_t *manifest, size_t remaining, int64_t deadline)
{
#ifdef XH_BLE_CONTROL
    if (!manifest && !xh_developer_enabled())
        return web_error(req, "403 Forbidden", "请上传已签名的 .xhota 固件包",
            "Upload a signed .xhota firmware package.");
#endif
    esp_err_t ready = xh_ota_prepare();
    if (ready == ESP_FAIL)
        return web_error(req, "503 Service Unavailable", "未能保存灯光设置，未写入固件",
            "Could not save the light settings. No firmware was written.");
    if (ready != ESP_OK)
        return web_error(req, "503 Service Unavailable", "未能确认灯光输出已关闭，未写入固件",
            "Could not confirm that the light is off. No firmware was written.");

    esp_ota_handle_t handle;
    if (esp_ota_begin(target, OTA_WITH_SEQUENTIAL_WRITES, &handle) != ESP_OK)
        return web_error(req, "500 Internal Server Error", "无法开始写入 OTA 分区",
            "Could not start writing to the OTA partition.");
    esp_err_t err = ESP_OK;
#ifdef XH_BLE_CONTROL
    psa_hash_operation_t hash = PSA_HASH_OPERATION_INIT;
    if (manifest && (psa_hash_setup(&hash, PSA_ALG_SHA_256) != PSA_SUCCESS ||
                     psa_hash_update(&hash, (const uint8_t *)header, sizeof(*header)) != PSA_SUCCESS))
        err = ESP_FAIL;
#endif
    if (err == ESP_OK) err = esp_ota_write(handle, header, sizeof(*header));
    uint8_t buffer[2048];
    while (err == ESP_OK && remaining) {
        int n = receive_before(req, (char *)buffer, remaining < sizeof(buffer) ? remaining : sizeof(buffer), deadline);
        if (n <= 0) break;
#ifdef XH_BLE_CONTROL
        if (manifest && psa_hash_update(&hash, buffer, n) != PSA_SUCCESS) {
            err = ESP_FAIL;
            break;
        }
#endif
        err = esp_ota_write(handle, buffer, n);
        remaining -= n;
    }
#ifdef XH_BLE_CONTROL
    bool verified = manifest ? !remaining && err == ESP_OK && xh_ota_digest_valid(&hash, manifest)
                             : xh_developer_enabled();
    psa_hash_abort(&hash);
#else
    bool verified = true;
#endif
    if (err != ESP_OK) {
        esp_ota_abort(handle);
        return web_error(req, "500 Internal Server Error", "写入失败，原固件仍可启动",
            "Write failed. The current firmware can still boot.");
    }
    if (remaining || !verified) {
        esp_ota_abort(handle);
        if (remaining)
            return web_error(req, "408 Request Timeout", "上传中断，原固件仍可启动",
                "Upload interrupted. The current firmware can still boot.");
        return web_error(req, "400 Bad Request", "固件摘要不符或开发者模式已关闭",
            "Firmware digest mismatch or developer mode disabled.");
    }
    if (esp_ota_end(handle) != ESP_OK)
        return web_error(req, "400 Bad Request", "固件完整性或芯片兼容性校验失败",
            "The firmware is corrupted or incompatible with this chip.");
    if (esp_ota_set_boot_partition(target) != ESP_OK)
        return web_error(req, "500 Internal Server Error", "设置启动分区失败", "Could not set the boot partition.");
    restarting = true;
    httpd_resp_set_type(req, "application/json");
    esp_err_t sent = httpd_resp_sendstr(req, "{\"accepted\":true}");
    if (esp_timer_start_once(reboot_timer, 900000) != ESP_OK) esp_restart();
    return sent;
}

static bool read_exact(httpd_req_t *req, void *dst, size_t len, int64_t deadline)
{
    char *p = dst;
    while (len) {
        int n = receive_before(req, p, len, deadline);
        if (n <= 0) return false;
        p += n;
        len -= n;
    }
    return true;
}

esp_err_t ota_upload(httpd_req_t *req)
{
    int64_t deadline = esp_timer_get_time() + XH_OTA_RECEIVE_US;
    const esp_partition_t *target = esp_ota_get_next_update_partition(NULL);
    size_t remaining = req->content_len;
    const uint8_t *manifest = NULL;
    size_t overhead = 0;
#ifdef XH_BLE_CONTROL
    overhead = XH_OTA_MANIFEST_SIZE;
#endif
    if (restarting) return web_error(req, "409 Conflict", "设备正在重启", "The device is restarting.");
    if (!target || remaining > target->size + overhead)
        return web_error(req, "413 Content Too Large", "固件超过 OTA 分区容量",
            "The firmware is too large for the OTA partition.");
    ota_header_t header;
    if (remaining < sizeof(header))
        return web_error(req, "400 Bad Request", "固件文件不完整",
            "The firmware file is incomplete.");
    if (!reboot_timer) {
        esp_timer_create_args_t args = {.callback = reboot, .name = "xh_ota_restart"};
        if (esp_timer_create(&args, &reboot_timer) != ESP_OK)
            return web_error(req, "500 Internal Server Error", "无法安排重启", "Could not schedule a restart.");
    }
    size_t received = 0;
#ifdef XH_BLE_CONTROL
    uint8_t prefix[XH_OTA_MANIFEST_SIZE];
    if (!read_exact(req, prefix, 1, deadline))
        return web_error(req, "408 Request Timeout", "上传中断", "Upload interrupted.");
    if (prefix[0] == XH_OTA_SIGNED) {
        remaining -= sizeof(prefix);
        if (remaining < sizeof(header))
            return web_error(req, "400 Bad Request", "签名包不完整", "Incomplete firmware package.");
        if (!read_exact(req, prefix + 1, sizeof(prefix) - 1, deadline))
            return web_error(req, "408 Request Timeout", "上传中断", "Upload interrupted.");
        if (xh_ota_u32(prefix + 1) != remaining || !xh_ota_signature_valid(prefix))
            return web_error(req, "400 Bad Request", "固件签名或长度不符",
                "Invalid firmware signature or length.");
        manifest = prefix;
    } else {
        if (remaining > target->size)
            return web_error(req, "413 Content Too Large", "固件超过 OTA 分区容量",
                "The firmware is too large for the OTA partition.");
        if (prefix[0] != ESP_IMAGE_HEADER_MAGIC)
            return web_error(req, "400 Bad Request", "固件格式不符", "Invalid firmware format.");
        if (!xh_developer_enabled())
            return web_error(req, "403 Forbidden", "请上传已签名的 .xhota 固件包",
                "Upload a signed .xhota firmware package.");
        memcpy(&header, prefix, 1);
        received = 1;
    }
#endif
    if (!read_exact(req, (uint8_t *)&header + received, sizeof(header) - received, deadline))
        return web_error(req, "408 Request Timeout", "上传中断", "Upload interrupted.");
    if (!xh_ota_header_valid(&header))
        return web_error(req, "400 Bad Request", "请选择玄晖的 ESP32-C3 应用镜像",
            "Select an ESP32-C3 application image for XuanHui.");
    if (!network_claim_ota())
        return web_error(req, "409 Conflict", "设备正在换网、更新或恢复出厂",
            "The device is switching networks, updating or resetting to factory settings.");
    esp_err_t err = install_update(req, target, &header, manifest, remaining - sizeof(header), deadline);
    // Even an interrupted HTTP reply must not unlock a selected boot slot.
    if (!restarting) xh_ota_failed();
    return err;
}

#include <string.h>
#include "xuanhui-hub.h"
#include "pd.h"
#include "power.h"
#include "settings.h"
#include "esp_app_desc.h"
#include "esp_app_format.h"
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "esp_timer.h"

static esp_timer_handle_t reboot_timer;
static bool restarting;

typedef struct {
    esp_image_header_t image;
    esp_image_segment_header_t segment;
    esp_app_desc_t app;
} ota_header_t;

static void reboot(void *arg)
{
    esp_restart();
}

// Match the release and test-build labels accepted by ota.py and the console.
static bool valid_version(const esp_app_desc_t *app)
{
    for (size_t i = 0; i < sizeof(app->version); ++i) {
        char c = app->version[i];
        if (!c) return i > 0;
        if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) continue;
        if (!i || (c != '.' && c != '-' && c != '+')) return false;
    }
    return false;
}

static esp_err_t install_update(httpd_req_t *req, const esp_partition_t *target,
                                const ota_header_t *header)
{
    unsigned generation = xh_ota_generation();
    if (pd_wait_request_idle() != ESP_OK || power_wait_idle(generation) != ESP_OK)
        return web_error(req, "503 Service Unavailable", "未能确认灯光输出已关闭，未写入固件",
            "Could not confirm that the light is off. No firmware was written.");
    if (settings_wait_ota(generation) != ESP_OK)
        return web_error(req, "503 Service Unavailable", "未能保存灯光设置，未写入固件",
            "Could not save the light settings. No firmware was written.");
    if (power_wait_idle(generation) != ESP_OK)
        return web_error(req, "503 Service Unavailable", "灯光输出状态异常，未写入固件",
            "The light output is in an unexpected state. No firmware was written.");

    esp_ota_handle_t handle;
    if (esp_ota_begin(target, OTA_WITH_SEQUENTIAL_WRITES, &handle) != ESP_OK)
        return web_error(req, "500 Internal Server Error", "无法开始写入 OTA 分区",
            "Could not start writing to the OTA partition.");
    esp_err_t err = esp_ota_write(handle, header, sizeof(*header));
    size_t remaining = req->content_len - sizeof(*header);
    char buffer[2048];
    while (err == ESP_OK && remaining) {
        int n = httpd_req_recv(req, buffer, remaining < sizeof(buffer) ? remaining : sizeof(buffer));
        if (n <= 0) {
            esp_ota_abort(handle);
            return web_error(req, "408 Request Timeout", "上传中断，原固件仍可启动",
                "Upload interrupted. The current firmware can still boot.");
        }
        err = esp_ota_write(handle, buffer, n);
        remaining -= n;
    }
    if (err != ESP_OK) {
        esp_ota_abort(handle);
        return web_error(req, "500 Internal Server Error", "写入失败，原固件仍可启动",
            "Write failed. The current firmware can still boot.");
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

esp_err_t ota_upload(httpd_req_t *req)
{
    const esp_partition_t *target = esp_ota_get_next_update_partition(NULL);
    size_t remaining = req->content_len;
    if (restarting) return web_error(req, "409 Conflict", "设备正在重启", "The device is restarting.");
    if (!target || remaining > target->size)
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
    while (received < sizeof(header)) {
        int n = httpd_req_recv(req, (char *)&header + received, sizeof(header) - received);
        if (n <= 0) return web_error(req, "408 Request Timeout", "上传中断", "Upload interrupted.");
        received += n;
    }
    if (header.image.magic != ESP_IMAGE_HEADER_MAGIC || header.image.chip_id != CONFIG_IDF_FIRMWARE_CHIP_ID ||
        header.app.magic_word != ESP_APP_DESC_MAGIC_WORD || !valid_version(&header.app) ||
        strncmp(header.app.project_name, esp_app_get_description()->project_name, sizeof(header.app.project_name)))
        return web_error(req, "400 Bad Request", "请选择玄晖的 ESP32-C3 应用镜像",
            "Select an ESP32-C3 application image for XuanHui.");
    if (!network_claim_ota())
        return web_error(req, "409 Conflict", "设备正在换网、更新或恢复出厂",
            "The device is switching networks, updating or resetting to factory settings.");
    esp_err_t err = install_update(req, target, &header);
    // Even an interrupted HTTP reply must not unlock a selected boot slot.
    if (!restarting) xh_ota_failed();
    return err;
}

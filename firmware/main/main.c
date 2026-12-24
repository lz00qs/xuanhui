#include "board.h"
#include "identity.h"
#ifndef XH_LOAD_BENCH
#include "homekit.h"
#endif
#include "xuanhui-hub.h"
#include "pd.h"
#include "power.h"
#include "settings.h"
#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_timer.h"
#include "nvs_flash.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

void hex_encode(const uint8_t *bytes, size_t size, char *out)
{
    static const char digits[] = "0123456789abcdef";
    for (size_t i = 0; i < size; ++i) {
        *out++ = digits[bytes[i] >> 4];
        *out++ = digits[bytes[i] & 15];
    }
    *out = 0;
}

static void button_task(void *arg)
{
    TickType_t wake = xTaskGetTickCount();
    for (;;) {
        board_scan_buttons(esp_timer_get_time());
        xTaskDelayUntil(&wake, pdMS_TO_TICKS(XH_BOARD_BUTTON_SCAN_MS));
    }
}

static void reject_pending_image(esp_err_t cause)
{
    ESP_LOGE("xh_ota", "OTA startup verification failed: %s", esp_err_to_name(cause));
    esp_err_t err = esp_ota_mark_app_invalid_rollback_and_reboot();
    // With no bootable fallback, retain the existing maintenance behavior.
    ESP_LOGE("xh_ota", "OTA rollback unavailable: %s", esp_err_to_name(err));
}

void app_main(void)
{
    esp_ota_img_states_t state;
    bool pending = esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) == ESP_OK &&
                   state == ESP_OTA_IMG_PENDING_VERIFY;
    esp_err_t board_err = board_init();
    // Keep the short 10 ms poll ahead of I2C and HTTP password derivation.
    if (board_err == ESP_OK && xTaskCreate(button_task, "xh_buttons", 3072, NULL, 7, NULL) != pdPASS)
        board_err = ESP_ERR_NO_MEM;
    if (board_err != ESP_OK)
        ESP_LOGE("xh_main", "Board startup failed, lighting disabled: %s", esp_err_to_name(board_err));

    for (;;) {
        esp_err_t flash = nvs_flash_init();
        if (flash == ESP_OK) flash = settings_init();
        if (flash == ESP_OK) break;
        if (pending) {
            reject_pending_image(flash);
            pending = false;
        }
        ESP_LOGE("xh_main", "NVS init or recovery failed (%s), preserving contents", esp_err_to_name(flash));
        vTaskDelay(pdMS_TO_TICKS(2000));
    }
#ifndef XH_LOAD_BENCH
    xh_set_language(homekit_english());
#endif
    network_start();
    // Event loop is ready. A missing adapter or CH224Q never blocks maintenance.
    if (board_err == ESP_OK) {
        board_err = settings_start();
        if (board_err != ESP_OK) ESP_LOGE("xh_main", "Settings worker unavailable");
    }
    if (board_err == ESP_OK) {
        board_err = power_start();
        if (board_err != ESP_OK) ESP_LOGE("xh_main", "Power self-test or task startup failed");
    }
    if (board_err == ESP_OK) {
        board_err = power_wait_idle(0);
        if (board_err != ESP_OK) ESP_LOGE("xh_light", "Startup output shutdown could not be verified");
    }
    if (board_err == ESP_OK) {
        board_err = pd_start();
        if (board_err != ESP_OK) ESP_LOGE("xh_main", "PD task unavailable");
    }
    web_start();
    if (pending) {
        if (board_err != ESP_OK) reject_pending_image(board_err);
        else ESP_ERROR_CHECK(esp_ota_mark_app_valid_cancel_rollback());
    }
#ifndef XH_LOAD_BENCH
    if (board_err == ESP_OK) homekit_start();
#endif
}

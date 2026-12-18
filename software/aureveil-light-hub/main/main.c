#include "board.h"
#include "hub.h"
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
        xTaskDelayUntil(&wake, pdMS_TO_TICKS(BOARD_BUTTON_SCAN_MS));
    }
}

void app_main(void)
{
    esp_err_t board_err = board_init();
    // Keep the short 10 ms poll ahead of I2C and HTTP password derivation.
    if (board_err == ESP_OK && xTaskCreate(button_task, "hub_buttons", 3072, NULL, 7, NULL) != pdPASS)
        board_err = ESP_ERR_NO_MEM;
    if (board_err != ESP_OK)
        ESP_LOGE("hub", "Board startup failed, lighting disabled: %s", esp_err_to_name(board_err));

    esp_err_t flash;
    while ((flash = nvs_flash_init()) != ESP_OK) {
        ESP_LOGE("hub", "NVS init failed (%s), preserving contents", esp_err_to_name(flash));
        vTaskDelay(pdMS_TO_TICKS(2000));
    }
    settings_init();
    network_start();
    // Event loop is ready. A missing adapter or CH224Q never blocks maintenance.
    if (board_err == ESP_OK) {
        board_err = settings_start();
        if (board_err != ESP_OK) ESP_LOGE("hub", "Settings worker unavailable");
    }
    if (board_err == ESP_OK) {
        board_err = power_start();
        if (board_err != ESP_OK) ESP_LOGE("hub", "Power self-test or task startup failed");
    }
    if (board_err == ESP_OK) {
        board_err = pd_start();
        if (board_err != ESP_OK) ESP_LOGE("hub", "PD task unavailable");
    }
    web_start();
    // Keep maintenance available, but never confirm a failed board startup.
    if (board_err != ESP_OK) return;
    esp_ota_img_states_t state;
    if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) == ESP_OK &&
        state == ESP_OTA_IMG_PENDING_VERIFY)
        ESP_ERROR_CHECK(esp_ota_mark_app_valid_cancel_rollback());
}

#include <stdio.h>
#include "hub.h"
#include "esp_ota_ops.h"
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

void app_main(void)
{
    ESP_ERROR_CHECK(nvs_flash_init());
    network_start();
    web_start();
    esp_ota_img_states_t state;
    if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) == ESP_OK &&
        state == ESP_OTA_IMG_PENDING_VERIFY)
        ESP_ERROR_CHECK(esp_ota_mark_app_valid_cancel_rollback());

    TickType_t wake = xTaskGetTickCount();
    for (;;) {
        puts("hellow world");
        fflush(stdout);
        xTaskDelayUntil(&wake, pdMS_TO_TICKS(1000));
    }
}

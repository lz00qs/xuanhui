#include "board.h"
#ifdef XH_APP_TEST
#include "app-test.h"
#endif
#include "identity.h"
#ifndef XH_LOAD_BENCH
#include "homekit.h"
#endif
#include "xuanhui-hub.h"
#include "pd.h"
#include "power.h"
#include "scan-diag.h"
#include "settings.h"
#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#ifdef XH_BLE_LAB
#include "ble-lab.h"
#elif defined(XH_BLE_CONTROL)
#include "ble-control.h"
#elif defined(CONFIG_BT_ENABLED)
#error "Bluetooth is not supported on the load fixture"
#endif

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

// Only before the power task exists. Leave the web console running and use
// the normal debounce/release policy, with destructive gestures disabled.
static void wait_control_restart(void)
{
    ESP_LOGW("xh_main", "Control unavailable: hold SW1 for 2 s and release to restart");
    reset_button_t button = {0};
    unsigned generation = xh_ota_generation();
    for (;;) {
        unsigned keys = board_keys();
        unsigned current = xh_ota_generation();
        bool allowed = !(keys & WHEEL_MASK) && xh_operation() == XH_NORMAL && generation == current;
        generation = current;
        reset_event_t event = reset_scan(&button, (keys & BOARD_BOOT) != 0, allowed, true,
                                         esp_timer_get_time() / 1000);
        if (event == RESET_EARLY && button.pressed >= SW1_BOOT_GUARD_MS &&
            button.report.held_ms >= 1500 && button.report.held_ms <= 2500) {
            bool high = true;
            if (board_read_en(&high) == ESP_OK && !high && xh_claim(XH_UPDATING))
                esp_restart();
        }
        vTaskDelay(pdMS_TO_TICKS(XH_BOARD_BUTTON_SCAN_MS));
    }
}

void app_main(void)
{
    esp_ota_img_states_t state;
    bool pending = esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) == ESP_OK &&
                   state == ESP_OTA_IMG_PENDING_VERIFY;
    esp_err_t board_err = board_init();
    bool buttons_ready = board_err == ESP_OK;
    // Keep the short 10 ms poll ahead of I2C and HTTP password derivation.
    if (board_err == ESP_OK && xTaskCreate(button_task, "xh_buttons", 3072, NULL, 7, NULL) != pdPASS)
        board_err = ESP_ERR_NO_MEM;
    if (board_err != ESP_OK)
        ESP_LOGE("xh_main", "Board startup failed, lighting disabled: %s", esp_err_to_name(board_err));
    scan_diag_boot();

    esp_err_t startup = settings_init();
    if (startup == ESP_OK) {
#ifndef XH_LOAD_BENCH
        xh_set_language(homekit_english());
#endif
        startup = network_start();
    }
    if (startup != ESP_OK) {
        if (pending) reject_pending_image(startup);
        ESP_LOGE("xh_main", "Storage or network unavailable (%s), preserving configuration",
                 esp_err_to_name(startup));
        // The button logger alone cannot recognize a long press. Do not
        // trust SW1 if the input pins were never successfully initialized.
        if (buttons_ready) settings_boot_recovery();
        return;
    }
    // Event loop is ready. A missing adapter or CH224Q never blocks maintenance.
    if (board_err == ESP_OK) {
        board_err = settings_start();
        if (board_err != ESP_OK) ESP_LOGE("xh_main", "Settings worker unavailable");
    }
    if (board_err == ESP_OK) {
        board_err = power_start();
        if (board_err != ESP_OK) ESP_LOGE("xh_main", "Power self-test or task startup failed");
    }
    // Later PD or idle checks can fail with a running SW1 handler.
    bool control_started = board_err == ESP_OK;
    if (board_err == ESP_OK) {
        board_err = power_wait_idle(0);
        if (board_err != ESP_OK) ESP_LOGE("xh_light", "Startup output shutdown could not be verified");
    }
    if (board_err == ESP_OK) {
        board_err = pd_start();
        if (board_err != ESP_OK) ESP_LOGE("xh_main", "PD task unavailable");
    }
    web_start();
#ifdef XH_BLE_CONTROL
    if (board_err == ESP_OK) {
        xh_ble_start();
        // A pending image must bring up GATT before it can retire the
        // fallback, even when there is no Wi-Fi infrastructure nearby.
        if (pending) {
            xh_ble_status_t ble = {0};
            for (unsigned i = 0; i < 100 && !ble.available; ++i) {
                vTaskDelay(pdMS_TO_TICKS(50));
                xh_ble_status(&ble);
            }
            if (!ble.available) board_err = ESP_ERR_TIMEOUT;
        }
    }
#endif
    if (pending) {
#ifdef XH_APP_TEST_ROLLBACK
        // Exercise the bootloader's real rollback path only after OTA.
        if (esp_ota_check_rollback_is_possible()) {
            ESP_LOGW("xh_test", "Injecting failure before confirming the new image");
            board_err = ESP_FAIL;
        }
#endif
        if (board_err != ESP_OK) reject_pending_image(board_err);
        else ESP_ERROR_CHECK(esp_ota_mark_app_valid_cancel_rollback());
    }
#ifdef XH_APP_TEST
    app_test_console_start();
#endif
    if (buttons_ready && !control_started) wait_control_restart();
#ifndef XH_LOAD_BENCH
    if (board_err == ESP_OK) homekit_start();
#endif
#ifdef XH_BLE_LAB
    if (board_err == ESP_OK) ble_lab_start();
#endif
#ifdef XH_SCAN_USB
    if (board_err == ESP_OK) scan_usb_run();
#endif
}

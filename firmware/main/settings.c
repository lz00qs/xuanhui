#include "settings.h"
#ifdef XH_BLE_CONTROL
#include "ble-control.h"
#endif
#include "power.h"
#include "xuanhui-hub.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_system.h"
#include "nvs_flash.h"
#include "freertos/FreeRTOS.h"
#ifndef XH_LOAD_BENCH
#include "freertos/semphr.h"
#include "homekit-store.h"
#endif
#include "freertos/task.h"

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static settings_report_t report;
// Owned by app_main through startup, then by the settings worker.
static bool flash_ready;
#ifndef XH_LOAD_BENCH
static lamp_input_t lamp_input;
static SemaphoreHandle_t lamp_write_lock;
#endif

static esp_err_t load_settings(void)
{
    // Always complete a previously requested erase before loading network.
    esp_err_t err = settings_open(&report.stored, &report.source);
    if (err == ESP_OK && report.source == PREF_INVALID)
        ESP_LOGW("xh_settings", "Invalid lighting record, using defaults");
#ifndef XH_LOAD_BENCH
    if (err == ESP_OK) {
        if (!lamp_write_lock) lamp_write_lock = xSemaphoreCreateMutex();
        if (!lamp_write_lock) return ESP_ERR_NO_MEM;
        lamp_input = settings_read_lamp_input();
    }
#endif
    return err;
}

static esp_err_t storage_attempts(esp_err_t (*operation)(void))
{
    esp_err_t err = ESP_FAIL;
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        if (attempt) vTaskDelay(pdMS_TO_TICKS(250));
        if (!flash_ready) {
            err = nvs_flash_init();
            if (err != ESP_OK) continue;
            flash_ready = true;
        }
        err = operation();
        if (err == ESP_OK) break;
    }
    return err;
}

esp_err_t settings_init(void)
{
    return storage_attempts(load_settings);
}

#ifndef XH_LOAD_BENCH
lamp_input_t settings_lamp_input(void)
{
    portENTER_CRITICAL(&lock);
    lamp_input_t input = lamp_input;
    portEXIT_CRITICAL(&lock);
    return input;
}

esp_err_t settings_set_lamp_input(lamp_input_t input)
{
    input = lamp_input_defaults(input);
    xSemaphoreTake(lamp_write_lock, portMAX_DELAY);
    esp_err_t err = settings_write_lamp_input(input);
    if (err == ESP_OK) {
        portENTER_CRITICAL(&lock);
        lamp_input = input;
        portEXIT_CRITICAL(&lock);
    }
    xSemaphoreGive(lamp_write_lock);
    return err;
}
#endif

void settings_snapshot(settings_report_t *out)
{
    portENTER_CRITICAL(&lock);
    *out = report;
    portEXIT_CRITICAL(&lock);
}

// The power task is either not running yet or fenced by XH_RESETTING.
// Re-arm from all-up every time, including after a failed erase. In
// particular a stuck BOOT key cannot authorize an erase or a restart.
static void await_reset_press(void)
{
    ESP_LOGW("xh_settings", "Recovery: release SW1, hold for 10 s, then release to reset");
    reset_button_t button = {0};
    while (reset_scan(&button, (board_keys() & BOARD_BOOT) != 0, true, false,
                      esp_timer_get_time() / 1000) != RESET_EXECUTE)
        vTaskDelay(pdMS_TO_TICKS(XH_BOARD_BUTTON_SCAN_MS));
}

static void erase_and_restart(void)
{
    esp_err_t err;
    while ((err = storage_attempts(settings_erase)) != ESP_OK) {
        // Neither erase the partition nor boot with partially erased settings.
        ESP_LOGE("xh_settings", "Factory reset incomplete (%s)", esp_err_to_name(err));
        await_reset_press();
    }
    ESP_LOGW("xh_settings", "Factory reset complete, waiting for BOOT release");
    int64_t released = -1;
    for (;;) {
        int64_t now = esp_timer_get_time() / 1000;
        if (board_keys() & BOARD_BOOT) released = -1;
        else if (released < 0) released = now;
        else if (now - released >= SW1_RELEASE_MS) esp_restart();
        vTaskDelay(pdMS_TO_TICKS(XH_BOARD_BUTTON_SCAN_MS));
    }
}

void settings_boot_recovery(void)
{
    if (!xh_claim(XH_RESETTING)) return;
    await_reset_press();
    erase_and_restart();
}

static void factory_reset(void)
{
    // The owner gate has already closed. Drain an in-flight Wi-Fi commit
    // before creating the durable marker. This task is the only light writer.
    web_forget_session();
    network_forget();
#ifdef XH_BLE_CONTROL
    xh_ble_drain();
#endif
#ifndef XH_LOAD_BENCH
    homekit_store_drain();
    xSemaphoreTake(lamp_write_lock, portMAX_DELAY);
    xSemaphoreGive(lamp_write_lock);
#endif
    erase_and_restart();
}

static void worker(void *arg)
{
    settings_report_t view;
    settings_snapshot(&view);
    pref_tracker_t tracker = {.candidate = view.stored, .stored = view.stored};
    for (;;) {
        xh_operation_t owner = xh_operation();
        if (owner == XH_RESETTING) factory_reset();
        power_report_t power;
        power_snapshot(&power);
        const wheel_report_t *s = &power.wheel;
        int64_t now = esp_timer_get_time() / 1000;
        // Only raw user preferences. Never persist on/off, overlays, stage
        // limits, fixture mappings or a frame of an unfinished animation.
        if (s->intent.brightness_pct && now - power.updated_ms < 100) {
            preference_t p = {s->intent.brightness_pct, s->intent.cct_k, s->last_direction};
            bool updating = owner == XH_UPDATING;
            bool flush = updating && power.ota_generation == xh_ota_generation() &&
                         power.ota_generation != view.ota_generation && power_output_off(&power);
            bool busy = s->adjusting || s->active || power.reset.phase == RESET_HELD ||
                        power.reset.phase == RESET_RELEASE || owner != XH_NORMAL;
            bool due = pref_due(&tracker, p, busy, now);
            esp_err_t err = ESP_OK;
            if (due || (flush && tracker.pending)) {
                err = flush ? settings_write_ota(p) : settings_write(p);
                if (err == ESP_OK) {
                    tracker.stored = view.stored = p;
                    tracker.pending = false;
                    ++view.writes;
                } else {
                    tracker.since = now;
                    ++view.failures;
                    ESP_LOGE("xh_settings", "Preference save failed: %s", esp_err_to_name(err));
                }
            }
            if (flush) {
                view.ota_generation = power.ota_generation;
                view.ota_result = err;
            }
            view.pending = tracker.pending;
            portENTER_CRITICAL(&lock);
            report = view;
            portEXIT_CRITICAL(&lock);
        }
        vTaskDelay(pdMS_TO_TICKS(40));
    }
}

esp_err_t settings_wait_ota(unsigned generation)
{
    int64_t deadline = esp_timer_get_time() + 500000;
    while (esp_timer_get_time() < deadline) {
        settings_report_t view;
        settings_snapshot(&view);
        if (view.ota_generation == generation) return view.ota_result;
        vTaskDelay(1);
    }
    return ESP_ERR_TIMEOUT;
}

esp_err_t settings_start(void)
{
    return xTaskCreate(worker, "xh_settings", 4096, NULL, 4, NULL) == pdPASS ?
           ESP_OK : ESP_ERR_NO_MEM;
}

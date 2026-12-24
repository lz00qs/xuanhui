#include "settings.h"
#include "power.h"
#include "xuanhui-hub.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#ifndef XH_LOAD_BENCH
#include "freertos/semphr.h"
#include "homekit-store.h"
#endif
#include "freertos/task.h"

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static settings_report_t report;
#ifndef XH_LOAD_BENCH
static lamp_input_t lamp_input;
static SemaphoreHandle_t lamp_write_lock;
#endif

esp_err_t settings_init(void)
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

static void factory_reset(void)
{
    // The owner gate has already closed. Drain an in-flight Wi-Fi commit
    // before creating the durable marker. This task is the only light writer.
    web_forget_session();
    network_forget();
#ifndef XH_LOAD_BENCH
    homekit_store_drain();
    xSemaphoreTake(lamp_write_lock, portMAX_DELAY);
#endif
    esp_err_t err;
    while ((err = settings_erase()) != ESP_OK) {
        ESP_LOGE("xh_settings", "Factory reset incomplete (%s), retrying", esp_err_to_name(err));
        vTaskDelay(pdMS_TO_TICKS(2000));
    }
#ifndef XH_LOAD_BENCH
    xSemaphoreGive(lamp_write_lock);
#endif
    ESP_LOGW("xh_settings", "Factory reset complete, waiting for BOOT release");
    int64_t released = -1;
    for (;;) {
        int64_t now = esp_timer_get_time() / 1000;
        if (board_keys() & BOARD_BOOT) released = -1;
        else if (released < 0) released = now;
        else if (now - released >= SW1_RELEASE_MS) esp_restart();
        vTaskDelay(pdMS_TO_TICKS(10));
    }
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

#include "settings.h"
#include "power.h"
#include "hub.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static settings_report_t report;

void settings_init(void)
{
    // Always complete a previously requested erase before loading network.
    esp_err_t err;
    while ((err = settings_open(&report.stored, &report.source)) != ESP_OK) {
        ESP_LOGE("settings", "NVS recovery pending (%s), retrying", esp_err_to_name(err));
        vTaskDelay(pdMS_TO_TICKS(2000));
    }
    if (report.source == PREF_INVALID) ESP_LOGW("settings", "Invalid lighting record, using defaults");
}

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
    esp_err_t err;
    while ((err = settings_erase()) != ESP_OK) {
        ESP_LOGE("settings", "Factory reset incomplete (%s), retrying", esp_err_to_name(err));
        vTaskDelay(pdMS_TO_TICKS(2000));
    }
    ESP_LOGW("settings", "Factory reset complete, waiting for BOOT release");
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
        if (hub_operation() == HUB_RESETTING) factory_reset();
        power_report_t power;
        power_snapshot(&power);
        const sw2_report_t *s = &power.sw2;
        int64_t now = esp_timer_get_time() / 1000;
        // Only raw user preferences. Never persist on/off, overlays, stage
        // limits, fixture mappings or a frame of an unfinished animation.
        if (s->intent.brightness_pct && now - power.updated_ms < 100) {
            preference_t p = {s->intent.brightness_pct, s->intent.cct_k, s->last_direction};
            bool busy = s->adjusting || s->active || power.reset.phase == RESET_HELD ||
                        power.reset.phase == RESET_RELEASE || hub_operation() != HUB_NORMAL;
            if (pref_due(&tracker, p, busy, now)) {
                esp_err_t err = settings_write(p);
                if (err == ESP_OK) {
                    tracker.stored = view.stored = p;
                    tracker.pending = false;
                    ++view.writes;
                } else {
                    tracker.since = now;
                    ++view.failures;
                    ESP_LOGE("settings", "Preference save failed: %s", esp_err_to_name(err));
                }
            }
            view.pending = tracker.pending;
            portENTER_CRITICAL(&lock);
            report = view;
            portEXIT_CRITICAL(&lock);
        }
        vTaskDelay(pdMS_TO_TICKS(40));
    }
}

esp_err_t settings_start(void)
{
    return xTaskCreate(worker, "hub_settings", 4096, NULL, 4, NULL) == pdPASS ?
           ESP_OK : ESP_ERR_NO_MEM;
}

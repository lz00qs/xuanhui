#include "pd.h"
#include "power.h"
#include "ch224q.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"

ESP_EVENT_DEFINE_BASE(XH_PD_EVENTS);
#ifdef XH_DEV_BOARD
// No request task, no I2C transactions and no inferred source budget.
void pd_snapshot(pd_report_t *out)
{
    *out = (pd_report_t){.status.state = PD_NO_LINK};
}

esp_err_t pd_wait_request_idle(void) { return ESP_OK; }

esp_err_t pd_start(void)
{
    ESP_LOGI("xh_pd", "Unloaded development board: CH224Q disabled, no PD budget");
    return ESP_OK;
}
#else
static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static pd_report_t latest;
static SemaphoreHandle_t request_lock;

static int64_t now_ms(void)
{
    return esp_timer_get_time() / 1000;
}

void pd_snapshot(pd_report_t *out)
{
    portENTER_CRITICAL(&lock);
    *out = latest;
    portEXIT_CRITICAL(&lock);
    pd_expire(&out->status, now_ms());
}

static void publish(const pd_report_t *report)
{
    static bool notify;
    const pd_status_t *s = &report->status;
    portENTER_CRITICAL(&lock);
    const pd_status_t *old = &latest.status;
    bool changed = s->state != old->state || s->floor_mv != old->floor_mv ||
                   s->available_ma != old->available_ma ||
                   ((s->raw.protocol ^ old->raw.protocol) & PD_PROTOCOL_MASK) ||
                   s->requested_mv != old->requested_mv || report->error != latest.error;
    latest = *report;
    portEXIT_CRITICAL(&lock);
    if (changed) {
        ESP_LOGI("xh_pd", "%s addr=%02x reg09=%02x reg50=%02x request_mV=%u floor_mV=%u err=%s",
                 pd_state_name(s->state), s->raw.address, s->raw.protocol, s->raw.current_50ma,
                 s->requested_mv, s->floor_mv, esp_err_to_name(report->error));
        notify = true;
    }
    if (notify && esp_event_post(XH_PD_EVENTS, XH_PD_CHANGED, NULL, 0, 0) == ESP_OK)
        notify = false;
}

static void pd_task(void *arg)
{
    pd_machine_t m = {0};
    pd_report_t report = {0};
    unsigned failures = 0;
    int64_t recheck = 0;
    for (;;) {
        if (recheck) {
            // No old PDO, output intent or I2C write may cross a failed
            // handoff. Only a fresh, confirmed idle output allows resampling.
            power_report_t power;
            power_snapshot(&power);
            int64_t now = now_ms();
            if (now < recheck || xh_operation() != XH_NORMAL || !power_output_off(&power) ||
                power.updated_ms < recheck || power.updated_ms > now || now - power.updated_ms >= 100) {
                vTaskDelay(pdMS_TO_TICKS(PD_POLL_MS));
                continue;
            }
            recheck = 0;
        }
        pd_sample_t sample;
        esp_err_t err = ch224q_sample(&sample);
        xSemaphoreTake(request_lock, portMAX_DELAY);
        xh_operation_t operation = xh_operation();
        m.pause_requests = operation == XH_UPDATING || operation == XH_RESETTING;
        uint16_t request = pd_step(&m, err == ESP_OK ? &sample : NULL, now_ms());
        if (request) {
            // Hold PD_REQUESTING until the sole output writer has observed
            // this exact sample and confirmed EN and both PWM channels low.
            report.status = m.status;
            report.error = ESP_OK;
            publish(&report);
            esp_err_t off = power_wait_off(m.status.sampled_ms);
            if (off != ESP_OK) {
                report.status = (pd_status_t){.state = PD_BOARD_ERROR};
                report.error = off;
                publish(&report);
                xSemaphoreGive(request_lock);
                // No command was issued. Preserve the write limit and
                // minimum interval, then require a new stable offer and a
                // new request-specific off acknowledgement before writing.
                m.status = (pd_status_t){.attempts = m.status.attempts - 1};
                m.samples = 0;
                recheck = now_ms() + 2000;
                continue;
            }
            ++report.writes;
            report.last_attempt_mv = request;
            err = ch224q_request(request);
            pd_write_result(&m, err == ESP_OK, now_ms());
        }
        if (err != ESP_OK) {
            ++report.io_errors;
            if (failures < 5) ++failures;
        } else failures = 0;
        report.status = m.status;
        report.error = err;
        publish(&report);
        xSemaphoreGive(request_lock);
        // Only this worker waits for I2C. On failure back off to 3.2 s between probes.
        vTaskDelay(pdMS_TO_TICKS(PD_POLL_MS << failures));
    }
}

esp_err_t pd_wait_request_idle(void)
{
    // After OTA has closed admission, let an already-started write finish.
    // PD sampling continues throughout the upload, including external drops.
    if (!request_lock) return ESP_ERR_INVALID_STATE;
    if (xSemaphoreTake(request_lock, pdMS_TO_TICKS(300)) != pdTRUE) return ESP_ERR_TIMEOUT;
    xSemaphoreGive(request_lock);
    return ESP_OK;
}

esp_err_t pd_start(void)
{
    request_lock = xSemaphoreCreateMutex();
    if (!request_lock) return ESP_ERR_NO_MEM;
    // HTTPD runs PBKDF2 at priority 5 on this single-core target. It must not
    // starve sampling past PD_STALE_MS and cause each login to renegotiate.
    return xTaskCreate(pd_task, "xh_pd", 4096, NULL, 6, NULL) == pdPASS ? ESP_OK : ESP_ERR_NO_MEM;
}
#endif

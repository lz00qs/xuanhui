#include "power.h"
#include "pd.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

// Order matches pd_voltage_code(). No independent VBUS measurement or
// validated LED/thermal/peak data yet. Zero entries deny physical output.
// See tests/power/README.md before approving a row or a cable limit.
static const power_config_t config = {
    .profiles = {
        {.nominal_mv = 5000}, {.nominal_mv = 9000}, {.nominal_mv = 12000},
        {.nominal_mv = 15000}, {.nominal_mv = 20000},
    },
};

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static power_request_t desired;
static power_report_t latest;

void power_submit(power_request_t request)
{
    portENTER_CRITICAL(&lock);
    desired = request;
    portEXIT_CRITICAL(&lock);
}

void power_snapshot(power_report_t *report)
{
    portENTER_CRITICAL(&lock);
    *report = latest;
    portEXIT_CRITICAL(&lock);
}

// This task is the sole output writer. It runs independently of I2C,
// network traffic and PD backoff. It never waits for the PD worker.
static void power_task(void *arg)
{
    power_control_t ctl = {0};
    for (;;) {
        pd_report_t pd;
        pd_snapshot(&pd);
        portENTER_CRITICAL(&lock);
        power_request_t request = desired;
        portEXIT_CRITICAL(&lock);
        power_state_t previous = ctl.report.state;
        power_step(&ctl, &config, &pd.status, request, esp_timer_get_time() / 1000);
        portENTER_CRITICAL(&lock);
        latest = ctl.report;
        portEXIT_CRITICAL(&lock);
        if (previous != POWER_BOARD_FAULT && ctl.report.state == POWER_BOARD_FAULT)
            ESP_LOGE("power", "Output feedback failed, disabled until reboot");
        // No catch-up burst of PWM writes if a tick was missed.
        vTaskDelay(pdMS_TO_TICKS(POWER_TICK_MS));
    }
}

esp_err_t power_wait_off(int64_t request_sample_ms)
{
    int64_t deadline = esp_timer_get_time() + 100000;
    while (esp_timer_get_time() < deadline) {
        power_report_t report;
        power_snapshot(&report);
        if (report.state == POWER_BOARD_FAULT) return ESP_ERR_INVALID_STATE;
        if (power_off_confirmed(&report, request_sample_ms)) return ESP_OK;
        vTaskDelay(1);
    }
    return ESP_ERR_TIMEOUT;
}

esp_err_t power_start(void)
{
    power_limit_t check;
    if (!power_selftest(&check)) return ESP_ERR_INVALID_STATE;
    return xTaskCreate(power_task, "hub_power", 4096, NULL, 7, NULL) == pdPASS
           ? ESP_OK : ESP_ERR_NO_MEM;
}

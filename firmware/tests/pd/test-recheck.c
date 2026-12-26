// Exercise the actual PD worker, including a failed handoff, without I2C.
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include "pd.h"
#include "power.h"
#include "freertos/semphr.h"

static bool mutex = true;
#define xSemaphoreCreateMutex() (&mutex)
#define ESP_ERR_NO_MEM 10
#define esp_event_post(base, id, data, size, ticks) ESP_OK
#include "../../main/pd.c"

static int64_t now = 100, failed_at;
static int checks, writes, samples;
static bool retry_ok;

void capture_log(const char *fmt, ...) { (void)fmt; }
int64_t esp_timer_get_time(void) { return now * 1000; }
xh_operation_t xh_operation(void)
{
    return failed_at && now - failed_at >= 3000 && now - failed_at < 3500 ? XH_UPDATING : XH_NORMAL;
}

void power_snapshot(power_report_t *p)
{
    int64_t dt = now - failed_at;
    *p = (power_report_t){.state = dt < 2400 ? POWER_BOARD_FAULT : POWER_IDLE,
                          .feedback_valid = true, .updated_ms = dt < 3000 ? now - 150 : now};
}

bool power_output_off(const power_report_t *p) { return p->state == POWER_IDLE; }
esp_err_t power_wait_off(int64_t sample)
{
    pd_report_t p;
    pd_snapshot(&p);
    assert(sample == now && p.status.state == PD_REQUESTING && !writes);
    if (!checks++) {
        failed_at = now;
        samples = 0;
        return ESP_ERR_TIMEOUT;
    }
    assert(now - failed_at >= 3700 && samples >= 3 && p.status.attempts == 1);
    retry_ok = true;
    return ESP_OK;
}

esp_err_t ch224q_sample(pd_sample_t *s)
{
    // Known valid 5 V / 12 V source from test-pd.c.
    *s = (pd_sample_t){.address = 0x22, .protocol = PD_ACTIVE, .current_50ma = 40,
        .caps = {0xa1,0x21,0x2c,0x91,0x01,0x00,0xc8,0xc0,0x03,0x00,0x27,0x45,0xdb,0x15}};
    if (failed_at) assert(now - failed_at >= 3500);
    ++samples;
    return ESP_OK;
}

esp_err_t ch224q_request(uint16_t mv)
{
    assert(retry_ok && mv == 12000 && xh_operation() == XH_NORMAL);
    ++writes;
    return ESP_OK;
}

void vTaskDelay(unsigned ms)
{
    assert(mutex && now < 8000);
    pd_report_t p;
    pd_snapshot(&p);
    if (writes) {
        assert(writes == 1 && checks == 2 && p.writes == 1 && !p.io_errors);
        puts("PASS PD handoff timeout, stale or latched output, OTA exclusion and fresh off proof");
        exit(0);
    }
    if (failed_at && !samples)
        assert(p.status.state == PD_BOARD_ERROR && !p.status.requested_mv && !p.writes);
    now += ms;
}
int main(void) { pd_start(); return 1; }

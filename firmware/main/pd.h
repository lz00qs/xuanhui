#pragma once

#include "esp_event.h"
#include "pd-policy.h"

// Readers re-fetch the latest snapshot on a change and check expiry on every use.
ESP_EVENT_DECLARE_BASE(XH_PD_EVENTS);
enum { XH_PD_CHANGED };

typedef struct {
    pd_status_t status;
    esp_err_t error;
    uint32_t writes, io_errors;
    uint16_t last_attempt_mv;
} pd_report_t;

esp_err_t pd_start(void);
esp_err_t pd_wait_request_idle(void);
void pd_snapshot(pd_report_t *out);

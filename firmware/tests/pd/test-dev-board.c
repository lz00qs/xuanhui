#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "pd.h"

void capture_log(const char *format, ...) { (void)format; }

int main(void)
{
    pd_report_t report;
    assert(pd_start() == ESP_OK);
    assert(pd_wait_request_idle() == ESP_OK);
    memset(&report, 0xff, sizeof(report));
    pd_snapshot(&report);
    assert(report.status.state == PD_NO_LINK && report.error == ESP_OK);
    assert(!report.writes && !report.io_errors && !report.last_attempt_mv);
    assert(!report.status.requested_mv && !report.status.available_ma);
    assert(!report.status.inferred_mv && !report.status.floor_mv);
    puts("PASS unloaded CH340 board: no I2C driver, PD request or supply budget");
    return 0;
}

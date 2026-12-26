#include "scan-diag.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static const char *const TAG = "xh_scan_diag";

static const char *reset_name(esp_reset_reason_t reason)
{
    switch (reason) {
    case ESP_RST_POWERON: return "power-on";
    case ESP_RST_SW: return "software";
    case ESP_RST_PANIC: return "panic";
    case ESP_RST_INT_WDT: return "interrupt-wdt";
    case ESP_RST_TASK_WDT: return "task-wdt";
    case ESP_RST_WDT: return "wdt";
    case ESP_RST_BROWNOUT: return "brownout";
    case ESP_RST_USB: return "usb";
    case ESP_RST_PWR_GLITCH: return "power-glitch";
    case ESP_RST_CPU_LOCKUP: return "cpu-lockup";
    default: return "other";
    }
}

void scan_diag_boot(void)
{
    esp_reset_reason_t reason = esp_reset_reason();
    ESP_LOGI(TAG, "boot reset=%s(%d)", reset_name(reason), (int)reason);
}

void scan_diag_mark(const char *stage, esp_err_t rc, unsigned count)
{
    ESP_LOGI(TAG, "%s rc=%d n=%u", stage, rc, count);
}

// Called on the HTTPD task only. Keep intermediate markers free of heap walks.
void scan_diag_sample(const char *stage, esp_err_t rc, unsigned count)
{
    multi_heap_info_t heap;
    heap_caps_get_info(&heap, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    ESP_LOGI(TAG, "%s rc=%d n=%u internal=%zu/%zu/%zu http_hwm=%u",
             stage, rc, count, heap.total_free_bytes, heap.minimum_free_bytes,
             heap.largest_free_block, (unsigned)uxTaskGetStackHighWaterMark(NULL));
}

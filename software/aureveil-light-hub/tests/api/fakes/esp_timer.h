#pragma once
#include "esp_err.h"
#include <stddef.h>
#include <stdint.h>

typedef const char *esp_timer_handle_t;
typedef struct {
    void (*callback)(void *);
    void *arg;
    const char *name;
} esp_timer_create_args_t;
int64_t esp_timer_get_time(void);
static inline esp_err_t esp_timer_create(const esp_timer_create_args_t *args, esp_timer_handle_t *out)
{
    // Use the ordinary control cadence without the optional latch wakeup.
    *out = args->arg ? NULL : args->name;
    return ESP_OK;
}
#define esp_timer_start_once(timer, us) ((timer) && (us) > 0 ? ESP_OK : ESP_FAIL)
#define esp_timer_restart esp_timer_start_once
#define esp_timer_stop(timer) ((timer) ? ESP_OK : ESP_FAIL)

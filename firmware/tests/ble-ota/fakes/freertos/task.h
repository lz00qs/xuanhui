#pragma once
#define pdPASS 1
#define pdMS_TO_TICKS(ms) (ms)
#define uxTaskGetStackHighWaterMark(task) 2048
#define xTaskCreate(fn, name, stack, arg, priority, out) defer_worker(fn, arg)
int defer_worker(void (*task)(void *), void *arg);
void vTaskDelay(unsigned ms);
#define vTaskDelete(task) ((void)0)

#pragma once
// Run the real control loop synchronously. Each delay is one test step.
typedef void *TaskHandle_t;
#define pdPASS 1
#define pdTRUE 1
#define pdMS_TO_TICKS(ms) (ms)
#define xTaskCreate(fn, name, stack, arg, priority, task) ((fn)(arg), pdPASS)
#define xTaskGetCurrentTaskHandle() ((TaskHandle_t)1)
#define xTaskNotifyGive(task) ((void)(task))
#define ulTaskNotifyTake(clear, ticks) ((void)0)
void vTaskDelay(unsigned ms);

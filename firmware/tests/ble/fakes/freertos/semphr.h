#pragma once
// All host callbacks and HTTP control requests execute in sequence.
typedef bool StaticSemaphore_t;
typedef bool *SemaphoreHandle_t;
#define xSemaphoreCreateMutexStatic(p) (*(p) = true, (p))
#define xSemaphoreCreateBinaryStatic(p) (*(p) = false, (p))
#define xSemaphoreTake(p, timeout) (*(p) && (*(p) = false, true))
#define xSemaphoreGive(p) do { assert(!*(p)); *(p) = true; } while (0)
#define uxTaskGetStackHighWaterMark(task) 1024
#define vTaskDelete(task) ((void)(task))
#define ESP_ERR_TIMEOUT 5
#define ESP_LOGW ESP_LOGI

#pragma once
#include <stdbool.h>
typedef bool *SemaphoreHandle_t;
static bool held;
#define xSemaphoreCreateMutex() (&held)
#define xSemaphoreTake(m, delay) do { assert(!*(m)); *(m) = true; } while (0)
#define xSemaphoreGive(m) do { assert(*(m)); *(m) = false; } while (0)

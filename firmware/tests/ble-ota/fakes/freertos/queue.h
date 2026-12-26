#pragma once
#include <stddef.h>
typedef void *QueueHandle_t;
QueueHandle_t xQueueCreate(unsigned slots, size_t item_size);
int xQueueSend(QueueHandle_t queue, const void *block, unsigned ticks);
int xQueueReceive(QueueHandle_t queue, void *block, unsigned ticks);
void vQueueDelete(QueueHandle_t queue);

#pragma once
void capture_log(const char *format, ...);
#define ESP_LOGI(tag, ...) capture_log(__VA_ARGS__)
#define ESP_LOGE(tag, ...) capture_log(__VA_ARGS__)

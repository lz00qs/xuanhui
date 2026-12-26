#pragma once
#include "esp_err.h"
#include <stdint.h>
#include <stddef.h>

enum { NVS_READWRITE, ESP_ERR_NVS_NOT_FOUND = 20, ESP_ERR_NVS_TYPE_MISMATCH };
typedef int nvs_handle_t;
esp_err_t nvs_open(const char *space, int mode, nvs_handle_t *handle);
esp_err_t nvs_set_u8(nvs_handle_t h, const char *key, uint8_t v);
esp_err_t nvs_get_u8(nvs_handle_t h, const char *key, uint8_t *v);
esp_err_t nvs_set_u64(nvs_handle_t h, const char *key, uint64_t v);
esp_err_t nvs_get_u64(nvs_handle_t h, const char *key, uint64_t *v);
esp_err_t nvs_set_str(nvs_handle_t h, const char *key, const char *v);
esp_err_t nvs_get_str(nvs_handle_t h, const char *key, char *v, size_t *n);
esp_err_t nvs_commit(nvs_handle_t h);
esp_err_t nvs_set_blob(nvs_handle_t h, const char *key, const void *v, size_t n);
esp_err_t nvs_erase_key(nvs_handle_t h, const char *key);
enum { NVS_READONLY = 2 };
void nvs_close(nvs_handle_t h);
esp_err_t nvs_erase_all(nvs_handle_t h);
esp_err_t nvs_get_blob(nvs_handle_t h, const char *key, void *v, size_t *n);

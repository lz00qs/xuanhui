#pragma once

#include <stdbool.h>
#include "esp_err.h"

typedef struct {
    bool available;
    bool incomplete_bonds;
    unsigned connections, authenticated, bonds, remaining_s, stack_free;
} xh_ble_status_t;

void xh_ble_start(void);
// Only for first-time Wi-Fi setup when the BLE host has never started.
bool xh_ble_store_empty(void);
// Called by the Wi-Fi worker while a physical pairing window is open.
void xh_ble_retry(void);
void xh_ble_status(xh_ble_status_t *out);
esp_err_t xh_ble_clear(void);
// The physical recovery gesture is valid only for full or damaged stores.
esp_err_t xh_ble_clear_local(void);
void xh_ble_drain(void);

#pragma once

#include <stdbool.h>
#include "esp_err.h"

// A torn write can leave disjoint identities in the two five-row tables.
enum { XH_BLE_PEER_LIMIT = 10, XH_BLE_PEER_ID_SIZE = 15 };

typedef struct {
    bool available;
    bool incomplete_bonds;
    bool busy; // A bond change is queued or still being completed by NimBLE.
    unsigned connections, authenticated, bonds, remaining_s, stack_free;
    unsigned peer_count;
    struct {
        char id[XH_BLE_PEER_ID_SIZE]; // Address type and identity in display order, e.g. 1-112233445566.
        bool connected;
    } peers[XH_BLE_PEER_LIMIT];
} xh_ble_status_t;

void xh_ble_start(void);
// Only for first-time Wi-Fi setup when the BLE host has never started.
bool xh_ble_store_empty(void);
// Called by the Wi-Fi worker while a physical pairing window is open.
void xh_ble_retry(void);
void xh_ble_status(xh_ble_status_t *out);
bool xh_ble_peer_id_valid(const char *id);
// HTTPD only. Both outputs have room for XH_DEVICE_NAME_MAX bytes plus NUL.
// Missing labels on an existing bond are returned as empty strings.
esp_err_t xh_ble_peer_labels(const char *id, char *name, char *note);
esp_err_t xh_ble_set_peer_label(const char *id, bool note, const char *value);
esp_err_t xh_ble_remove(const char *id);
esp_err_t xh_ble_clear(void);
// The physical recovery gesture is valid only for full or damaged stores.
esp_err_t xh_ble_clear_local(void);
void xh_ble_drain(void);

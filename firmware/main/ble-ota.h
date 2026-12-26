#pragma once

#include <stdbool.h>
#include <stdint.h>

enum { XH_OTA_STATUS_SIZE = 64, XH_OTA_MANIFEST_SIZE = 101, XH_OTA_PACKET_SIZE = 244,
       XH_OTA_PREFIX_SIZE = 37 };

// These entry points are serialized on the NimBLE host. They never write Flash.
bool xh_ble_ota_busy(void);
void xh_ble_ota_disconnect(uint16_t conn);
void xh_ble_ota_reset(void);
void xh_ble_ota_status(uint8_t out[XH_OTA_STATUS_SIZE]);
int xh_ble_ota_write(uint16_t conn, bool data, const uint8_t *packet, unsigned len);

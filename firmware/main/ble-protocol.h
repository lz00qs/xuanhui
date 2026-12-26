#pragma once

#include <stddef.h>
#include "light.h"

enum { XH_BLE_COMMAND_BYTES = 4, XH_BLE_STATE_BYTES = 12 };

bool xh_ble_decode(const uint8_t *data, size_t len, light_patch_t *out);
void xh_ble_encode(uint8_t out[XH_BLE_STATE_BYTES], light_target_t target, uint64_t version);

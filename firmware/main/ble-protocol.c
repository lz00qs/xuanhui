#include "ble-protocol.h"

bool xh_ble_decode(const uint8_t *data, size_t len, light_patch_t *out)
{
    if (!data || len != XH_BLE_COMMAND_BYTES || !out) return false;
    light_patch_t patch = {
        .set_on = data[0] != 0xff, .on = data[0] == 1, .brightness = data[1],
        .cct_k = data[2] | (unsigned)data[3] << 8,
    };
    if ((patch.set_on && data[0] > 1) || patch.brightness > 100 ||
        (patch.cct_k && (patch.cct_k < LIGHT_WARM_K || patch.cct_k > LIGHT_COOL_K)) ||
        (!patch.set_on && !patch.brightness && !patch.cct_k)) return false;
    *out = patch;
    return true;
}

void xh_ble_encode(uint8_t out[XH_BLE_STATE_BYTES], light_target_t target, uint64_t version)
{
    out[0] = target.on;
    out[1] = target.brightness_pct;
    out[2] = target.cct_k;
    out[3] = target.cct_k >> 8;
    for (unsigned i = 0; i < 8; ++i) out[4 + i] = version >> (8 * i);
}

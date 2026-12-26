#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "ble-ota.h"
#include "ble-ota-key.h"
#include "psa/crypto.h"
#include "sodium/crypto_sign_ed25519.h"

// .xhota is the signed BLE START frame followed by the raw ESP application.
// Only BLE carries a length and digest for a developer BIN (no signature).
enum { XH_OTA_SIGNED = 1, XH_OTA_UNSIGNED = 2 };

static inline uint32_t xh_ota_u32(const uint8_t *p)
{
    uint32_t v;
    memcpy(&v, p, sizeof(v)); // ESP32-C3 is little-endian
    return v;
}

static inline bool xh_ota_signature_valid(const uint8_t *manifest)
{
    return manifest[0] == XH_OTA_SIGNED &&
           crypto_sign_ed25519_verify_detached(manifest + XH_OTA_PREFIX_SIZE, manifest,
                                                XH_OTA_PREFIX_SIZE, xh_ota_public_key) == 0;
}

static inline bool xh_ota_digest_valid(psa_hash_operation_t *hash, const uint8_t *manifest)
{
    uint8_t digest[32];
    size_t n;
    return psa_hash_finish(hash, digest, sizeof(digest), &n) == PSA_SUCCESS &&
           n == sizeof(digest) && !memcmp(digest, manifest + 5, sizeof(digest));
}

#pragma once

#include <ctype.h>
#include <stdbool.h>
#include <string.h>
#include "cJSON.h"
#include "display-name.h"

typedef enum {
    XH_BLE_INVALID, XH_BLE_START, XH_BLE_STOP, XH_BLE_REMOVE, XH_BLE_CLEAR, XH_BLE_NOTE
} xh_ble_action_t;

// LAN only identifies the lamp. On a trusted BLE link the caller also
// learns its own typed address, in the same format as /api/ble devices[].id.
static inline bool status_identity(cJSON *o, const char *device_id, const char *peer_id)
{
    return cJSON_AddStringToObject(o, "device_id", device_id) &&
           (!peer_id || (cJSON_AddStringToObject(o, "ble_peer_id", peer_id) &&
                         cJSON_AddBoolToObject(o, "ble_client_name", true)));
}

// The reporting client never supplies a target address or an administrator note.
static inline const char *ble_client_name(const cJSON *body)
{
    if (!cJSON_IsObject(body) || cJSON_GetArraySize(body) != 1) return NULL;
    const char *name = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "name"));
    return valid_device_name(name) ? name : NULL;
}

// Accept exactly one operation. Never fall back from an invalid remove to clear.
static inline xh_ble_action_t ble_action(const cJSON *body, const char **id, const char **note)
{
    int fields = cJSON_IsObject(body) ? cJSON_GetArraySize(body) : 0;
    const cJSON *pair = cJSON_GetObjectItemCaseSensitive(body, "pair");
    if (fields == 1 && cJSON_IsBool(pair)) return cJSON_IsTrue(pair) ? XH_BLE_START : XH_BLE_STOP;
    if (fields != 2) return XH_BLE_INVALID;
    *note = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "note"));
    if (*note) {
        *id = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "id"));
        return *id && **id && (!**note || valid_device_name(*note)) ? XH_BLE_NOTE : XH_BLE_INVALID;
    }
    if (!cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(body, "confirm"))) return XH_BLE_INVALID;
    if (cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(body, "clear"))) return XH_BLE_CLEAR;
    *id = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "remove"));
    return *id && **id ? XH_BLE_REMOVE : XH_BLE_INVALID;
}

// HTTP and BLE append a terminator after the received bytes. Limit nesting
// before cJSON descends, and prevent truncation of keys and string values.
static inline bool bounded_json(const char *s, size_t len)
{
    if (memchr(s, 0, len)) return false;
    bool quoted = false;
    unsigned depth = 0;
    for (; *s; s++) {
        if (quoted && *s == '\\' && s[1]) {
            if (*++s == 'u') {
                // cJSON decodes both U+0000 and malformed hex escapes to NUL.
                if (!strncmp(s + 1, "0000", 4)) return false;
                for (int i = 0; i < 4; ++i) {
                    ++s;
                    if (!isxdigit((unsigned char)*s)) return false;
                }
            }
        } else if (*s == '"') quoted = !quoted;
        else if (!quoted && (*s == '{' || *s == '[')) {
            if (++depth > 4) return false;
        } else if (!quoted && (*s == '}' || *s == ']')) {
            if (!depth) return false;
            depth--;
        }
    }
    return !depth && !quoted;
}

#pragma once

#include <stdint.h>
#include <string.h>
#include "identity.h"

// cJSON preserves raw UTF-8 bytes. Reject malformed sequences, controls,
// line breaks and blank labels before either storing or displaying them.
static inline bool valid_device_name(const char *name)
{
    if (!name || strlen(name) > XH_DEVICE_NAME_MAX) return false;
    bool visible = false;
    const uint8_t *p = (const uint8_t *)name;
    while (*p) {
        uint32_t cp = *p++;
        if (cp >= 0x80) {
            if (cp < 0xc2 || cp > 0xf4) return false;
            unsigned more = cp < 0xe0 ? 1 : cp < 0xf0 ? 2 : 3;
            cp &= 0x3f >> more;
            for (unsigned i = 0; i < more; ++i) {
                if ((*p & 0xc0) != 0x80) return false;
                cp = (cp << 6) | (*p++ & 0x3f);
            }
            if ((more == 2 && cp < 0x800) || (more == 3 && cp < 0x10000) ||
                (cp >= 0xd800 && cp <= 0xdfff) || cp > 0x10ffff) return false;
        }
        if (cp < 0x20 || (cp >= 0x7f && cp <= 0x9f) || cp == 0x2028 || cp == 0x2029)
            return false;
        if (cp != ' ' && cp != 0xa0 && cp != 0x1680 && !(cp >= 0x2000 && cp <= 0x200b) &&
            cp != 0x202f && cp != 0x205f && cp != 0x3000 && cp != 0xfeff) visible = true;
    }
    return visible;
}

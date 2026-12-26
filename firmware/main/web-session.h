#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "mbedtls/constant_time.h"

// The HTTP layer holds session_lock across every read, issue, revoke and clear.
#define XH_WEB_SESSION_US INT64_C(3600000000)
#define XH_WEB_SESSION_SLOTS 4
#define XH_WEB_SESSION_KEY_LEN 48

typedef struct {
    char key[XH_WEB_SESSION_KEY_LEN + 1];
    uint64_t scope; // 0 for HTTP, otherwise one BLE link for its entire lifetime.
    int64_t expires_us;
    int64_t used_us;
    bool active;
} web_session_slot_t;

typedef struct {
    web_session_slot_t slots[XH_WEB_SESSION_SLOTS];
} web_session_pool_t;

static inline void session_issue(web_session_pool_t *p, const char key[XH_WEB_SESSION_KEY_LEN + 1],
                                 int64_t now_us, uint64_t scope)
{
    if (now_us < 0) return;
    size_t victim = 0;
    bool found_free = false;
    for (size_t i = 0; i < XH_WEB_SESSION_SLOTS; ++i) {
        web_session_slot_t *s = &p->slots[i];
        if (s->active && now_us >= s->expires_us) *s = (web_session_slot_t){0};
        if (!s->active) {
            if (!found_free) {
                victim = i;
                found_free = true;
            }
        } else if (!found_free && s->used_us < p->slots[victim].used_us) {
            victim = i;
        }
    }
    web_session_slot_t *slot = &p->slots[victim];
    memcpy(slot->key, key, sizeof(slot->key));
    slot->scope = scope;
    slot->expires_us = now_us + XH_WEB_SESSION_US;
    slot->used_us = now_us;
    slot->active = true;
}

static inline web_session_slot_t *session_find(web_session_pool_t *p, const char *token,
                                               int64_t now_us, uint64_t scope)
{
    if (now_us < 0 || !token || strlen(token) != XH_WEB_SESSION_KEY_LEN) return NULL;
    web_session_slot_t *matched = NULL;
    for (size_t i = 0; i < XH_WEB_SESSION_SLOTS; ++i) {
        web_session_slot_t *s = &p->slots[i];
        if (!s->active) continue;
        if (now_us >= s->expires_us) {
            *s = (web_session_slot_t){0};
            continue;
        }
        if (!mbedtls_ct_memcmp(s->key, token, sizeof(s->key)) && s->scope == scope) matched = s;
    }
    return matched;
}

static inline bool session_accepts(web_session_pool_t *p, const char *token, int64_t now_us, uint64_t scope)
{
    web_session_slot_t *s = session_find(p, token, now_us, scope);
    if (!s) return false;
    s->used_us = now_us;
    s->expires_us = now_us + XH_WEB_SESSION_US;
    return true;
}

static inline bool session_revoke(web_session_pool_t *p, const char *token, int64_t now_us, uint64_t scope)
{
    web_session_slot_t *s = session_find(p, token, now_us, scope);
    if (!s) return false;
    *s = (web_session_slot_t){0};
    return true;
}

static inline void session_clear_ble_scope(web_session_pool_t *p, uint64_t scope)
{
    if (!scope) return;
    for (size_t i = 0; i < XH_WEB_SESSION_SLOTS; ++i)
        if (p->slots[i].scope == scope) p->slots[i] = (web_session_slot_t){0};
}

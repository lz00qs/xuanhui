#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "mbedtls/constant_time.h"

// The HTTP layer holds session_lock across every read, replacement and revoke.
typedef struct {
    char key[49];
    int64_t expires_us;
} web_session_t;

#define XH_WEB_SESSION_US INT64_C(3600000000)

static inline void session_issue(web_session_t *s, const char key[49], int64_t now_us)
{
    memcpy(s->key, key, sizeof(s->key));
    s->expires_us = now_us + XH_WEB_SESSION_US;
}

static inline bool session_accepts(const web_session_t *s, const char *token, int64_t now_us)
{
    return now_us >= 0 && now_us < s->expires_us && strlen(token) == sizeof(s->key) - 1 &&
           !mbedtls_ct_memcmp(s->key, token, sizeof(s->key));
}

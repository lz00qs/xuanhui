#pragma once
#include "app-test.h"
#include "board.h"
#include <string.h>

typedef struct {
    char data[64];
    unsigned size;
    bool drop, cr;
} test_line_t;

// Ignore all of a malformed or oversized frame, including a valid suffix.
// The caller consumes the returned command before feeding the next byte.
static inline const char *test_feed(test_line_t *line, unsigned char c)
{
    if (c == '\n') {
        line->data[line->size] = '\0';
        bool valid = !line->drop && line->size > 4 && !memcmp(line->data, "XHT ", 4);
        line->size = 0;
        line->drop = line->cr = false;
        return valid ? line->data + 4 : NULL;
    }
    if (line->cr) line->drop = true;
    if (c == '\r') line->cr = true;
    else if (c < 32 || c > 126 || line->size == sizeof(line->data) - 1) line->drop = true;
    else line->data[line->size++] = c;
    return NULL;
}

// SW1 is restricted to named commands. In particular a long press cannot
// cross the factory reset threshold by choosing a large custom duration.
static inline unsigned test_wheel(const char *arg, unsigned *duration)
{
    static const struct { const char *prefix; unsigned mask; } keys[] = {
        {"left ", WHEEL_LEFT}, {"middle ", WHEEL_MIDDLE}, {"right ", WHEEL_RIGHT},
    };
    for (unsigned i = 0; i < sizeof(keys) / sizeof(*keys); ++i) {
        size_t n = strlen(keys[i].prefix);
        if (strncmp(arg, keys[i].prefix, n)) continue;
        arg += n;
        if (*arg == '0') return 0;
        unsigned ms = 0;
        while (*arg) {
            if (*arg < '0' || *arg > '9') return 0;
            ms = ms * 10 + (*arg++ - '0');
            if (ms > 8000) return 0;
        }
        if (ms < 80) return 0;
        *duration = ms;
        return keys[i].mask;
    }
    return 0;
}

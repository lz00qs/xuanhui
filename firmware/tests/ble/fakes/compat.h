#pragma once
#include <string.h>

#define ESP_ERR_NOT_FOUND 6

// ESP-IDF exposes explicit_bzero, which is absent on some C11 hosts.
static inline void host_clear(void *data, size_t length)
{
    volatile unsigned char *p = data;
    while (length--) *p++ = 0;
}
#define explicit_bzero host_clear

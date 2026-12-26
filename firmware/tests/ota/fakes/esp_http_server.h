#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    size_t content_len, left;
    const uint8_t *data;
} httpd_req_t;

static inline int httpd_req_recv(httpd_req_t *r, char *buf, size_t len)
{
    if (len > r->left) len = r->left;
    if (len > 73) len = 73; // Force fragmented signatures and application descriptors.
    memcpy(buf, r->data, len);
    r->data += len;
    r->left -= len;
    return (int)len;
}

#define httpd_resp_set_type(req, type) ((void)0)
#define httpd_resp_sendstr(req, data) ESP_OK

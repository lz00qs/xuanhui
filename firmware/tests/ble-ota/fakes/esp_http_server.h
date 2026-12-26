#pragma once
#include <stdlib.h>
// Link the shared header validation and shutdown path from main/ota.c.
// A BLE update must not enter HTTP request processing.
typedef struct { size_t content_len; } httpd_req_t;
static inline int httpd_req_recv(httpd_req_t *req, char *data, size_t len) { abort(); }
#define httpd_resp_set_type(req, type) abort()
#define httpd_resp_sendstr(req, data) (abort(), 0)

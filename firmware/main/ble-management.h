#pragma once

#include <stdatomic.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include "ble-control.h"

// Each link owns at most one request. While queued, HTTPD has a second
// reference. A new link can never observe a reply for a recycled handle.
enum { XH_MANAGEMENT_LIMIT = 1024, XH_REPLY_LIMIT = 8192 };
typedef struct {
    uint64_t scope;
    char peer_id[XH_BLE_PEER_ID_SIZE]; // From the trusted link, never from JSON.
    atomic_uint refs;
    atomic_bool done;
    uint16_t id, total, received, sent;
    unsigned code;
    char *reply;
    char request[];
} xh_management_t;

// Called by HTTPD while it owns the work item. The other reference is the link.
static inline bool management_attached(const xh_management_t *job)
{
    return atomic_load(&job->refs) > 1;
}

static inline void management_release(xh_management_t *job)
{
    if (job && atomic_fetch_sub(&job->refs, 1) == 1) {
        if (job->reply) {
            explicit_bzero(job->reply, strlen(job->reply));
            free(job->reply);
        }
        explicit_bzero(job->request, job->total);
        free(job);
    }
}

bool web_manage_async(xh_management_t *job);
void web_forget_ble_sessions(uint64_t scope);

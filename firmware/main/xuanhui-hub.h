#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"
#include "esp_http_server.h"

typedef struct {
    uint8_t salt[16];
    uint8_t digest[32];
} admin_key_t;

typedef struct {
    char ssid[33];
    char password[65];
    admin_key_t admin;
} xh_config_t;

typedef enum {
    XH_NETWORK_OK,
    XH_NETWORK_SAVE_FAILED,
    XH_NETWORK_CONNECT_FAILED,
} network_error_t;

typedef struct {
    bool configured;
    bool connecting;
    bool recovery_ap;
    char ssid[33];
    char ip[16];
    network_error_t error;
} network_status_t;

typedef struct {
    char ssid[33];
    char password[25];
} maintenance_ap_t;

void network_start(void);
void network_forget(void);
void web_forget_session(void);
void network_status(network_status_t *out);
bool network_admin(admin_key_t *out);
bool network_maintenance_ap(maintenance_ap_t *out);
bool network_submit(const xh_config_t *candidate, bool was_configured);
bool network_claim_ota(void);
void web_start(void);
esp_err_t web_error(httpd_req_t *req, const char *status, const char *zh, const char *en);
esp_err_t ota_upload(httpd_req_t *req);
void hex_encode(const uint8_t *bytes, size_t size, char *out);

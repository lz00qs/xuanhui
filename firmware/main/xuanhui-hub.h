#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include "esp_err.h"
#include "esp_http_server.h"
#include "identity.h"
#include "wifi-scan.h"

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
#ifdef XH_BLE_CONTROL
    char device_name[XH_DEVICE_NAME_MAX + 1];
#endif
} network_status_t;

typedef struct {
    char ssid[33];
    char password[25];
} maintenance_ap_t;

esp_err_t network_start(void);
#ifdef XH_BLE_CONTROL
typedef enum { XH_PAIR_IDLE, XH_PAIR_OPEN, XH_PAIR_PENDING } xh_pair_state_t;
xh_pair_state_t network_pair_state(void);
bool network_pair_granted(void);
// Authenticated management only. SW2 approval is still required to bond.
bool network_pair_start_ble(void);
bool network_ble_removal_begin(void);
void network_ble_removal_end(void);
bool network_pair_clear_bonds(void);
void network_pair_decide(bool accept);
int64_t network_pair_deadline(void);
uint32_t network_pair_request(void);
int network_pair_result(uint32_t id);
void network_pair_finish(uint32_t id, bool success);
void network_pair_cancel(void);
bool network_pair_ap(void);
bool network_setup_allowed(void);
bool network_ble_enabled(void);
bool network_lan_enabled(void);
bool network_admin_set(void);
bool network_set_admin(const admin_key_t *admin);
esp_err_t network_set_device_name(const char *name);
bool network_set_lan(bool enabled);
bool network_set_ble(bool enabled);
bool xh_developer_enabled(void);
bool network_developer_pending(void);
bool network_developer_request(bool enabled);
void network_button_release(int64_t pressed_ms, unsigned held_ms);
#endif
void network_forget(void);
void web_forget_session(void);
void network_status(network_status_t *out);
bool network_admin(admin_key_t *out);
bool network_maintenance_ap(maintenance_ap_t *out);
esp_err_t network_scan(network_ap_t aps[XH_SCAN_LIMIT], uint16_t *count, bool setup_only);
bool network_submit(const xh_config_t *candidate, bool was_configured);
bool network_claim_ota(void);
void web_start(void);
esp_err_t web_error(httpd_req_t *req, const char *status, const char *zh, const char *en);
esp_err_t ota_upload(httpd_req_t *req);
void hex_encode(const uint8_t *bytes, size_t size, char *out);

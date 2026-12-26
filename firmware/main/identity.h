#pragma once
#include <stdbool.h>

#define XH_NAME "玄晖"
#define XH_NAME_EN "XuanHui"
#define XH_MANUFACTURER "XuanHui"
#define XH_MODEL "XH-HUB-01"
#define XH_HOSTNAME "xuanhui-hub"

#define XH_NVS "xuanhui"
// ESP-IDF NimBLE's persistent store. Keep in sync with ble_store_nvs.c.
#define XH_NVS_BLE "nimble_bond"
#define XH_NVS_HOMEKIT "xh_homekit"
#define XH_NVS_HAP_MAIN "xh_hap_main"
#define XH_NVS_HAP_CTRL "xh_hap_ctrl"

// Stable after network_start(), shared by HTTP and HAP discovery.
void xh_set_language(bool english);
const char *xh_name(void);
const char *xh_instance_name(void);
const char *xh_local_address(void);

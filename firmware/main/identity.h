#pragma once
#include <stdbool.h>

#ifdef XH_APP_TEST
#define XH_NAME "玄晖 测试板"
#define XH_NAME_EN "XuanHui Test Board"
#else
#define XH_NAME "玄晖"
#define XH_NAME_EN "XuanHui"
#endif
#define XH_MANUFACTURER "XuanHui"
#define XH_MODEL "XH-HUB-01"
#define XH_HOSTNAME "xuanhui-hub"
#define XH_DEVICE_NAME_MAX 48 // UTF-8 bytes, excluding NUL

#define XH_INSTANCE_NAME_MAX (XH_DEVICE_NAME_MAX + 5) // space + Wi-Fi MAC suffix
#define XH_BLE_NAME_MAX 29 // legacy scan response minus AD length and type

#define XH_NVS "xuanhui"
#define XH_NVS_DEVICE_NAME "xh_device_name"
// ESP-IDF NimBLE's persistent store. Keep in sync with ble_store_nvs.c.
#define XH_NVS_BLE "nimble_bond"
#define XH_NVS_BLE_PEERS "xh_ble_peers"
#define XH_NVS_HOMEKIT "xh_homekit"
#define XH_NVS_HAP_MAIN "xh_hap_main"
#define XH_NVS_HAP_CTRL "xh_hap_ctrl"

// Device identity and the factory language stay fixed after network_start().
void xh_set_language(bool english);
const char *xh_device_id(void);
const char *xh_name(void);
// Copy live names into caller-owned storage.
void xh_instance_name(char out[XH_INSTANCE_NAME_MAX + 1]);
void xh_ble_name(char out[XH_BLE_NAME_MAX + 1]);
const char *xh_local_address(void);

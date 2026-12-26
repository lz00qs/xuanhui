#pragma once

#ifdef XH_SCAN_DIAG
#include "esp_err.h"

void scan_diag_boot(void);
void scan_diag_mark(const char *stage, esp_err_t rc, unsigned count);
void scan_diag_sample(const char *stage, esp_err_t rc, unsigned count);
#else
#define scan_diag_boot() ((void)0)
#define scan_diag_mark(stage, rc, count) ((void)0)
#define scan_diag_sample(stage, rc, count) ((void)0)
#endif

#ifdef XH_SCAN_USB
#include <stdbool.h>

enum { XH_SETUP_SSID_SIZE = sizeof("XuanHui-FFFF") };
// Check the original, unconfigured setup AP. ssid may be NULL.
bool network_usb_setup(char ssid[XH_SETUP_SSID_SIZE]);
bool scan_usb_is_loopback(int fd);
void scan_usb_run(void);
#endif

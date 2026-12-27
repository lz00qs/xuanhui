#pragma once
#if !defined(XH_APP_TEST) || defined(XH_DEV_BOARD) || defined(XH_LOAD_BENCH) || defined(XH_BLE_LAB)
#error "Virtual peripherals are exclusive to the App test build"
#endif

#include <stdbool.h>

void app_test_console_start(void);
const char *app_test_profile(void);
bool app_test_select(const char *name);
void app_test_fault(void);

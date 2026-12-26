#pragma once
#include <stdlib.h>
#ifdef XH_TEST_REBOOT
void test_reboot(void);
#define esp_restart test_reboot
#else
#define esp_restart abort
#endif
enum { ESP_ERR_NO_MEM = 10, ESP_ERR_TIMEOUT };

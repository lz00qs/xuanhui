#pragma once

#include <stdbool.h>
#include "cJSON.h"

// Call after NVS recovery, before network_start() publishes the shared name.
bool homekit_english(void);
void homekit_start(void);
cJSON *homekit_status(void);
bool homekit_enable(bool enable);
bool homekit_set_language(const char *language);
bool homekit_unpair(void);

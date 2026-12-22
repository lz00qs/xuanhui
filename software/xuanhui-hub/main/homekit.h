#pragma once

#include <stdbool.h>
#include "cJSON.h"

void homekit_start(void);
cJSON *homekit_status(void);
bool homekit_enable(bool enable);
bool homekit_unpair(void);

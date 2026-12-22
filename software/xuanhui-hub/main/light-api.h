#pragma once

#include "power.h"
#include "cJSON.h"

enum { LIGHT_BODY_MAX = 192 };

bool light_parse(const char *data, size_t len, light_patch_t *out);
cJSON *light_response(const light_view_t *view, const char *boot, int64_t now_ms);

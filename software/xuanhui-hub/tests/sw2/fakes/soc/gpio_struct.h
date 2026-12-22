#pragma once
#include <stdint.h>
typedef struct { struct { uint32_t data; } in; } gpio_dev_t;
extern gpio_dev_t GPIO;

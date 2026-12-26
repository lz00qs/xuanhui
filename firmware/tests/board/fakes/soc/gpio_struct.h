#pragma once
#include "../../../wheel/fakes/soc/gpio_struct.h"

gpio_dev_t *board_test_gpio(void);
#define GPIO (*board_test_gpio())

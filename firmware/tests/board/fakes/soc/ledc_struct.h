#pragma once
#include "../../../wheel/fakes/soc/ledc_struct.h"

ledc_dev_t *board_test_ledc(void);
#define LEDC (*board_test_ledc())

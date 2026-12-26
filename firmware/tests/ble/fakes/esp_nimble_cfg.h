#pragma once
// The NimBLE host-only syscfg omits IDF's FreeRTOS cleanup extensions.
#define ble_npl_callout_deinit(c) ((void)(c))
#define ble_npl_event_deinit(e) ((void)(e))

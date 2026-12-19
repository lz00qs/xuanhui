#pragma once

#include "light.h"

enum {
    SAVE_STABLE_MS = 2000, SW1_DOWN_MS = 30, SW1_RELEASE_MS = 200,
    SW1_PREPARE_MS = 4200, SW1_WARN_MS = 5000, SW1_CONFIRM_MS = 8000,
    SW1_CANCEL_MS = 13000, SW1_FLASH_MS = 170, SW1_FLASH_PERIOD_MS = 340,
    SW1_HINT_END_MS = SW1_CONFIRM_MS + SW1_FLASH_PERIOD_MS + SW1_FLASH_MS,
    SW1_HINT_PCT = 10
};

typedef struct {
    uint16_t pct, k;
    int direction;
} preference_t;

#define PREF_DEFAULT { .pct = LIGHT_DEFAULT_PCT, .k = LIGHT_DEFAULT_K }

typedef struct {
    preference_t stored, candidate;
    int64_t since;
    bool pending;
} pref_tracker_t;

uint64_t pref_encode(preference_t p);
bool pref_decode(uint64_t raw, preference_t *out);
bool pref_due(pref_tracker_t *s, preference_t p, bool adjusting, int64_t now);

typedef enum { RESET_WAIT, RESET_READY, RESET_HELD, RESET_RELEASE, RESET_DONE } reset_phase_t;
typedef enum {
    RESET_NONE, RESET_ONE, RESET_TWO, RESET_EARLY, RESET_TIMEOUT, RESET_BOUNCE,
    RESET_SIMULATED, RESET_EXECUTE, RESET_BLOCKED,
} reset_event_t;

typedef struct {
    reset_phase_t phase;
    reset_event_t result;
    bool rehearsal;
    unsigned held_ms, single, twice, cancelled, simulated;
} reset_report_t;

typedef struct {
    reset_report_t report;
    bool initialized, down;
    int64_t pressed, edge, last, released;
    unsigned hints;
} reset_button_t;

reset_event_t reset_scan(reset_button_t *s, bool down, bool allowed, bool rehearsal, int64_t now);
bool reset_flash(unsigned ms);
const char *reset_event_name(reset_event_t e);

typedef enum { HUB_NORMAL, HUB_UPDATING, HUB_RESETTING, HUB_SWITCHING } hub_operation_t;
hub_operation_t hub_operation(void);
bool hub_claim(hub_operation_t action);
void hub_ota_failed(void);
void hub_finish_switch(void);
unsigned hub_ota_generation(void);

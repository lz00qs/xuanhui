#pragma once

#include "light.h"

enum { HK_ON, HK_BRIGHTNESS, HK_TEMPERATURE, HK_FIELDS };
typedef struct {
    unsigned present;
    int values[HK_FIELDS];
} homekit_write_t;

bool homekit_field(homekit_write_t *w, unsigned field, int value);
light_patch_t homekit_patch(const homekit_write_t *w);
int homekit_mired(unsigned kelvin);

typedef struct {
    char code[11], id[5];
} homekit_setup_t;

bool homekit_valid(const homekit_setup_t *setup);
bool homekit_generate(homekit_setup_t *setup, uint32_t (*random_word)(void));

// Start the SDK once. Link loss only withdraws publication and sessions.
typedef enum { HK_WAIT, HK_START, HK_WITHDRAW, HK_PUBLISH, HK_SYNC } homekit_action_t;
homekit_action_t homekit_action(bool started, bool failed, bool ready,
                                const char *published, const char *current);

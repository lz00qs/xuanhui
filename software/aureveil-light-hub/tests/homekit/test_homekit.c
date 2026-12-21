#include "homekit_policy.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint32_t seed = 42;
static uint32_t word(void)
{
    seed = seed * 1664525U + 1013904223U;
    return seed;
}
static uint32_t broken(void) { return 0; }

int main(void)
{
    assert(homekit_action(false, false, true, "", "") == HK_WAIT);
    assert(homekit_action(false, true, true, "", "a") == HK_WAIT);
    assert(homekit_action(false, false, true, "", "a") == HK_START);
    assert(homekit_action(true, false, true, "a", "a") == HK_SYNC);
    assert(homekit_action(true, false, false, "a", "a") == HK_WITHDRAW);
    assert(homekit_action(true, false, true, "a", "b") == HK_WITHDRAW);
    assert(homekit_action(true, false, true, "a", "") == HK_WITHDRAW);
    assert(homekit_action(true, false, false, "", "") == HK_WAIT);
    assert(homekit_action(true, false, true, "", "b") == HK_PUBLISH);
    puts("PASS startup failure, IP change, disabled, offline and republish without writes");
    homekit_setup_t setup, previous = {0};
    assert(!homekit_generate(&setup, broken));
    for (int i = 0; i < 10000; ++i) {
        assert(homekit_generate(&setup, word) && homekit_valid(&setup));
        assert(memcmp(&setup, &previous, sizeof(setup)));
        previous = setup;
    }
    const char *bad[] = {"111-11-111", "123-45-678", "876-54-321", "987-65-432",
                         "111-22-333", "031-45-154", "123-41-234", "12A-87-123"};
    for (unsigned i = 0; i < sizeof(bad)/sizeof(*bad); ++i) {
        strcpy(setup.code, bad[i]);
        assert(!homekit_valid(&setup));
    }
    assert(homekit_mired(2700) == 370 && homekit_mired(5000) == 200);
    for (unsigned k = 2701; k <= 5000; ++k)
        assert(homekit_mired(k) <= homekit_mired(k - 1));
    for (int i = 200; i <= 370; ++i) {
        homekit_write_t w = {0};
        assert(homekit_field(&w, HK_TEMPERATURE, i));
        light_patch_t p = homekit_patch(&w);
        assert(!p.set_on && p.cct_k >= 2700 && p.cct_k <= 5000);
        assert(homekit_mired(p.cct_k) == i);
        if (i == 370) assert(p.cct_k == 2700);
        if (i == 200) assert(p.cct_k == 5000);
    }
    for (int b = 0; b <= 100; ++b) {
        for (int order = 0; order < 6; ++order) {
            int value[] = {1,b,303};
            homekit_write_t w = {0};
            for (int j = 0; j < 3; ++j) {
                unsigned f = (order + j * (order < 3 ? 1 : 2)) % 3;
                assert(homekit_field(&w, f, value[f]));
            }
            assert(homekit_field(&w, HK_BRIGHTNESS, b));
            assert(!homekit_field(&w, HK_BRIGHTNESS, b ? 0 : 1));
            light_patch_t p = homekit_patch(&w);
            assert(p.set_on && p.on == !!b && p.brightness == (unsigned)b && p.cct_k == 3300);
        }
    }
    homekit_write_t w = {0};
    assert(!homekit_field(&w, HK_TEMPERATURE, 371) && !homekit_field(&w, HK_TEMPERATURE, 199));
    assert(!homekit_field(&w, HK_BRIGHTNESS, 101) && !homekit_field(&w, HK_BRIGHTNESS, -1));
    assert(!homekit_field(&w, HK_ON, 2) && !homekit_field(&w, HK_FIELDS, 0));
    assert(!w.present && homekit_field(&w, HK_BRIGHTNESS, 41));
    light_patch_t preset = homekit_patch(&w);
    assert(!preset.set_on && preset.brightness == 41);
    assert(homekit_field(&w, HK_ON, 0));
    preset = homekit_patch(&w);
    assert(preset.set_on && !preset.on && preset.brightness == 41);
    puts("PASS setup entropy failure, 10000 codes, all mireds, six write orders, zero and duplicates");
}

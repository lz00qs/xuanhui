#include <assert.h>
#include <stdio.h>
#include "wheel.h"

static wheel_t s;
static light_target_t t;
static int64_t now;

static void at(int64_t ms, unsigned keys)
{
    now = ms;
    wheel_scan(&s, &t, keys, now);
    assert(t.brightness_pct >= 1 && t.brightness_pct <= 100);
    assert(t.cct_k >= 2700 && t.cct_k <= 5000);
}

static void run(unsigned keys, int ms)
{
    for (int n = 0; n < ms; n += 10) at(now + 10, keys);
}

static void init(void)
{
    s = (wheel_t){0};
    t = (light_target_t)XH_LIGHT_DEFAULT_TARGET;
    now = 0;
    run(0, 60);
    assert(!s.report.blocked);
}

static void gesture(unsigned key, int duration)
{
    run(key, duration);
    run(0, 40);
    assert(!s.report.active && !s.report.adjusting && !s.report.blocked);
    assert(s.report.held_ms == (unsigned)duration && s.report.release_ms == 30);
}

static void edges(void)
{
    s = (wheel_t){0};
    t = (light_target_t)XH_LIGHT_DEFAULT_TARGET;
    run(WHEEL_MIDDLE, 9000);
    run(0, 40);
    assert(!t.on && !s.report.taps && !s.report.holds);
    run(WHEEL_MIDDLE, 20); run(0, 40);
    assert(!t.on);
    for (int n = 599; n <= 600; ++n) {
        init();
        int64_t start = now + 10;
        at(start, WHEEL_MIDDLE);
        at(start + 29, WHEEL_MIDDLE);
        assert(!s.report.active && !t.on);
        at(start + 30, WHEEL_MIDDLE);
        assert(s.report.active == WHEEL_MIDDLE && !t.on);
        at(start + 598, WHEEL_MIDDLE);
        at(start + n, 0);
        at(start + n + 29, 0);
        assert(!s.report.taps);
        at(start + n + 30, 0);
        assert(t.on && s.report.taps == (unsigned)(n == 599));
        assert(s.report.holds == (unsigned)(n == 600) && s.report.held_ms == (unsigned)n);
        printf("PASS %d ms: taps=%u holds=%u target=%u K release=%u ms\n",
               n, s.report.taps, s.report.holds, t.cct_k, s.report.release_ms);
    }
    init();
    run(WHEEL_MIDDLE, 10); run(0, 20); run(WHEEL_MIDDLE, 100);
    run(0, 10); run(WHEEL_MIDDLE, 10); run(0, 40);
    assert(t.on && s.report.taps == 1);
    for (int i = 0; i < 100; ++i) gesture(WHEEL_MIDDLE, 60);
    assert(t.on && s.report.taps == 101 && !s.report.last_direction);
    puts("PASS boot-held suppression, bouncing press/release and 100 consecutive taps");
}

static void holds(void)
{
    init();
    run(WHEEL_MIDDLE, 600);
    assert(!t.on);
    run(WHEEL_MIDDLE, 10);
    assert(t.on && t.cct_k == 4001 && s.report.adjusting);
    run(WHEEL_MIDDLE, 1000);
    assert(t.cct_k == 4500);
    run(0, 40);
    assert(t.cct_k == 4500 && s.report.holds == 1);
    gesture(WHEEL_MIDDLE, 100);
    assert(!t.on);
    gesture(WHEEL_MIDDLE, 100);
    assert(t.on);
    gesture(WHEEL_LEFT, 100);
    gesture(WHEEL_RIGHT, 100);
    gesture(WHEEL_MIDDLE, 1610);
    assert(t.cct_k == 4000 && s.report.last_direction == -1);
    gesture(WHEEL_MIDDLE, 1610);
    assert(t.cct_k == 4500 && s.report.holds == 3 && s.report.last_direction == 1);
    assert(light_change(&t, LIGHT_CCT, 2700));
    run(WHEEL_MIDDLE, 10000);
    assert(t.cct_k == 5000 && s.report.last_direction == 1);
    run(WHEEL_MIDDLE, 20000);
    assert(t.cct_k == 5000);
    run(0, 40);
    gesture(WHEEL_MIDDLE, 1610);
    assert(t.cct_k == 4500 && s.report.last_direction == -1);
    assert(light_change(&t, LIGHT_CCT, 5000));
    gesture(WHEEL_MIDDLE, 1610);
    assert(t.cct_k == 4500 && s.report.last_direction == -1);
    puts("PASS 4000 -> 4500 -> off/on -> 4000 -> 4500, endpoints, external CCT and direction");
}

static void sides(void)
{
    init();
    gesture(WHEEL_LEFT, 100);
    assert(t.on && t.brightness_pct == 45);
    gesture(WHEEL_RIGHT, 100);
    assert(t.brightness_pct == 50);
    run(WHEEL_RIGHT, 400);
    assert(t.brightness_pct == 55);
    run(WHEEL_RIGHT, 10);
    assert(t.brightness_pct == 56);
    run(WHEEL_RIGHT, 70);
    assert(t.brightness_pct == 56);
    run(WHEEL_RIGHT, 10);
    assert(t.brightness_pct == 57);
    at(now + 500, 0); // Late up, never apply the elapsed repeats.
    run(0, 30);
    assert(t.brightness_pct == 57 && s.report.repeats == 2);
    gesture(WHEEL_RIGHT, 10000);
    assert(t.brightness_pct == 100);
    gesture(WHEEL_LEFT, 10000);
    assert(t.brightness_pct == 1);
    assert(!s.report.last_direction);
    puts("PASS +/-5, 400/80 ms, late release, clamping to 1 and 100");

    init();
    s.min_pct = 48;
    s.max_pct = 57;
    gesture(WHEEL_LEFT, 100);
    assert(t.on && t.brightness_pct == 48 && s.at_limit);
    gesture(WHEEL_MIDDLE, 100);
    assert(!t.on && t.brightness_pct == 48);
    gesture(WHEEL_LEFT, 100);
    assert(t.on && t.brightness_pct == 48 && s.at_limit);
    gesture(WHEEL_RIGHT, 3000);
    assert(t.brightness_pct == 57 && s.at_limit && s.report.repeats == 4);
    gesture(WHEEL_LEFT, 3000);
    assert(t.brightness_pct == 48 && s.at_limit && s.report.repeats == 8);
    puts("PASS configured range, partial tap, wake at minimum, held key stops at each bound");
}

static void cancel(void)
{
    init();
    run(WHEEL_MIDDLE | WHEEL_LEFT, 100);
    run(WHEEL_MIDDLE, 1200);
    run(0, 50);
    assert(!t.on && s.report.conflicts == 1);
    run(WHEEL_RIGHT, 50);
    run(WHEEL_LEFT | WHEEL_RIGHT, 50);
    run(WHEEL_LEFT, 1000);
    run(0, 50);
    assert(t.on && t.brightness_pct == 55 && !s.report.left);
    run(WHEEL_MIDDLE, 900);
    unsigned k = t.cct_k;
    assert(k > 4000);
    light_change(&t, LIGHT_POWER, 0);
    wheel_cancel(&s);
    run(WHEEL_MIDDLE, 3000);
    run(0, 40);
    assert(!t.on && k == t.cct_k && !s.report.taps);
    gesture(WHEEL_MIDDLE, 900);
    assert(t.on && t.cct_k < k);
    run(WHEEL_LEFT, 600);
    unsigned pct = t.brightness_pct;
    light_change(&t, LIGHT_POWER, 0);
    wheel_cancel(&s);
    run(WHEEL_LEFT, 3000);
    run(0, 40);
    assert(!t.on && t.brightness_pct == pct);
    puts("PASS simultaneous and overlapping presses, remote off during CCT and brightness");
}

static void follow(void)
{
    init();
    light_control_t c = {0};
    unsigned applied = 0;
    int frozen = 0;
    for (int i = 0; i < 300; ++i) {
        run(i < 220 ? WHEEL_MIDDLE : 0, 10);
        power_request_t req = light_tick(&c, t, now, i >= 110, 3, 4, applied);
        applied = req.warm + req.cool > 500 ? 500 : req.warm + req.cool;
        if (i >= 110) assert(c.frame.cct_k == t.cct_k);
        if (i == 145) assert(c.frame.level_pct == 50 && !c.frame.fading);
        if (i == 219) frozen = t.cct_k;
        if (i >= 220) assert(t.cct_k == frozen && c.frame.cct_k == frozen);
    }
    assert(applied == 500 && t.brightness_pct == 50 && t.cct_k == 4795);
    assert(s.report.worst_release_ms <= WHEEL_DEBOUNCE_MS + XH_BOARD_BUTTON_SCAN_MS);
    printf("PASS offline, delayed enable, clipped output, no CCT tail, first up -> stop 0 ms, confirmed %u ms\n",
           s.report.worst_release_ms);
}

int main(void)
{
    edges();
    holds();
    sides();
    cancel();
    follow();
}

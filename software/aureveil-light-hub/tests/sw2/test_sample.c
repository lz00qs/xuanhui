#include <assert.h>
#include <stdio.h>
#include "sw2_sample.h"

static sw2_sample_t sample;
static power_control_t ctl;
static sw2_t key;
static light_target_t target;
static pd_status_t pd;
static board_feedback_t pins;
static int64_t now, deadline, enabled;
static bool freeze, fail_watch, fail_feedback;
static unsigned total(void) { return pins.warm + pins.cool; }

bool sample_guard_start(void)
{
    assert(!deadline && !pins.en && !total());
    deadline = now + 350;
    return true;
}
bool sample_guard_refresh(void)
{
    assert(deadline > now && pins.en);
    deadline = now + 350;
    return !fail_watch;
}
bool sample_guard_stop(void)
{
    assert(deadline && !pins.en && !total());
    deadline = 0;
    return true;
}
esp_err_t board_feedback(board_feedback_t *out) { *out = pins; return fail_feedback ? ESP_FAIL : ESP_OK; }
esp_err_t board_read_en(bool *out) { *out = pins.en; return ESP_OK; }
esp_err_t board_release_en(void)
{
    assert(deadline && !pins.en && !total());
    pins.en = true;
    enabled = now;
    return ESP_OK;
}
esp_err_t board_off(void) { pins = (board_feedback_t){0}; return ESP_OK; }
esp_err_t board_set_pwm(uint32_t w, uint32_t c)
{
    assert(pins.en && deadline > now && now - enabled >= 500);
    assert(w + c <= 4096 && w + pins.cool <= 4096 && pins.warm + c <= 4096);
    assert((!w || w >= 163) && (!c || c >= 163));
    pins.warm = w;
    pins.cool = c;
    return ESP_OK;
}

static void run(unsigned keys, unsigned ms)
{
    for (unsigned i = 0; i < ms; i += 10) {
        now += 10;
        if (!freeze) pd.sampled_ms = now;
        sw2_scan(&key, &target, keys, now);
        if (!sw2_sample_step(&sample, &ctl, &pd, target, keys & BOARD_BOOT, now)) {
            light_change(&target, LIGHT_POWER, 0);
            sw2_cancel(&key);
        }
        assert(now < deadline || !deadline);
        assert(pins.en == !!deadline);
        if (!pins.en) assert(!total());
    }
}
static void tap(unsigned keys)
{
    run(keys, 130);
    run(0, 60);
}
static void init(void)
{
    now = deadline = 0;
    freeze = fail_watch = fail_feedback = false;
    sample = (sw2_sample_t){0};
    ctl = (power_control_t){0};
    pins = (board_feedback_t){0};
    key = (sw2_t){0};
    target = (light_target_t){.brightness_pct = 57, .cct_k = 4060};
    pd = (pd_status_t){.state = PD_AMBIGUOUS, .available_ma = 3000,
        .requested_mv = 20000, .floor_mv = 5000,
        .raw = {.address=0x22, .protocol=0x88, .current_50ma=60,
            .caps={0xa1,0x67,0x2c,0x91,0x81,0x08,0x2c,0xd1,0x02,0x00,0x2c,0xb1,0x04,0x00,
                   0x2c,0x41,0x06,0x00,0x3c,0x32,0xdc,0xc0,0x3c,0x2d,0xa4,0xc1,0x57,0xbc,0xf4,0x7e}}};
    assert(pd_decode(pd.raw.caps, sizeof(pd.raw.caps), &pd.caps));
    run(SW2_MIDDLE, 2000);
    run(0, 300);
    assert(!target.on && !pins.en);
}
static void start(void)
{
    init();
    tap(SW2_MIDDLE);
    assert(target.on && pins.en && !total());
    run(0, 420);
    assert(!total());
    run(0, 600);
    assert(total() && pins.warm && pins.cool);
}

int main(void)
{
    start();
    unsigned level = total();
    printf("PASS boot held, 500 ms settle, 57%% 4060 K warm/cool %u/%u\n", pins.warm, pins.cool);
    run(0, 600000);
    assert(total() == level && pins.en);
    tap(SW2_LEFT);
    assert(target.brightness_pct == 52 && total() < level);
    tap(SW2_RIGHT);
    assert(target.brightness_pct == 57 && total() == level);
    run(SW2_MIDDLE, 1500);
    run(0, 90);
    unsigned k = target.cct_k;
    assert(k > 4060 && target.on);
    run(SW2_MIDDLE, 1500);
    run(0, 90);
    assert(target.cct_k < k && target.on);
    tap(SW2_MIDDLE);
    run(0, 400);
    assert(!target.on && !pins.en && !total() && !deadline);
    tap(SW2_RIGHT);
    run(0, 1100);
    assert(target.on && total() > level);
    tap(SW2_MIDDLE);
    tap(SW2_MIDDLE);
    run(0, 450);
    assert(target.on && pins.en && total() > level);
    puts("PASS ten simulated minutes, left/right, alternating CCT, off, wake, reverse");
    for (int color = 2700; color <= 5000; color += 100) {
        target.cct_k = color;
        target.follow_pct = target.follow_cct = true;
        unsigned last = 0;
        for (unsigned i = 1; i <= 100; ++i) {
            target.brightness_pct = i;
            run(0, 40);
            assert(total() > last && total() <= 4096);
            last = total();
        }
        assert(last == 4096);
        if (color == 2700) assert(!pins.cool);
        if (color == 5000) assert(!pins.warm);
    }
    for (int k2 = 5000; k2 >= 2700; --k2) {
        target.cct_k = k2;
        run(0, 10);
        assert(total() > 0 && total() <= 4096);
        // One latch of headroom, never a growing deficit until release.
        if (k2 > 2700 && k2 <= 4998) assert(total() >= 4088);
    }
    for (int k2 = 2700; k2 <= 5000; k2 += 5) {
        target.cct_k = k2;
        run(0, 10);
        assert(total() > 0 && total() <= 4096);
        if (k2 >= 2710 && k2 < 5000) assert(total() >= 4076);
    }
    puts("PASS 24 colors x 100 monotonic levels, full-scale crossfade and partial latches");
    for (int i = 0; i < 10; ++i) {
        start();
        switch (i) {
        case 0: pd.requested_mv = 5000; break;
        case 1: pd.raw.caps[18] ^= 1; break;
        case 2: pd.available_ma = 3050; break;
        case 3: pins.en = false; break;
        case 4: pd.state = PD_IO_ERROR; break;
        case 5: now += 90; break;
        case 6: freeze = true; run(0, 290); break;
        case 7: fail_feedback = true; break;
        case 8: fail_watch = true; run(0, 100); break;
        case 9: run(BOARD_BOOT, 10); break;
        }
        run(0, 10);
        assert(!target.on && !pins.en && !total() && !deadline);
        pd.state = PD_AMBIGUOUS;
        pd.requested_mv = 20000;
        run(0, 3000);
        assert(!pins.en && !total());
    }
    init();
    pd.requested_mv = 5000;
    tap(SW2_MIDDLE);
    pd.requested_mv = 20000;
    run(0, 3000);
    assert(!pins.en && !target.on);
    puts("PASS weak supply, source change, stale PD, late task, EN loss, guard, BOOT, no auto restart");
}

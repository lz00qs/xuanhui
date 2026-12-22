#include <assert.h>
#include <stdlib.h>
#include <math.h>
#include <stdio.h>
#include "power-control.h"

static board_feedback_t pins;
static int64_t now, last_zero, en_low, release;
static power_control_t ctrl;
static light_target_t t;
static power_config_t cfg;
static pd_status_t pd;

esp_err_t board_feedback(board_feedback_t *out) { *out = pins; return ESP_OK; }
esp_err_t board_read_en(bool *out) { *out = pins.en; return ESP_OK; }
esp_err_t board_off(void)
{
    en_low = now;
    pins = (board_feedback_t){0};
    return ESP_OK;
}
esp_err_t board_release_en(void)
{
    assert(!pins.en && !pins.warm && !pins.cool);
    release = now;
    pins.en = true;
    return ESP_OK;
}
esp_err_t board_set_pwm(uint32_t w, uint32_t c)
{
    assert(pins.en && now >= release + 50);
    assert(w + pins.cool <= POWER_PERIOD && c + pins.warm <= POWER_PERIOD);
    assert(w + c <= POWER_PERIOD);
    if (!w && !c) last_zero = now;
    pins.warm = w;
    pins.cool = c;
    return ESP_OK;
}

// Synthetic supply used exclusively by this test.
static void init(void)
{
    ctrl = (power_control_t){0};
    pins = (board_feedback_t){0};
    now = release = last_zero = en_low = 0;
    t = (light_target_t)XH_LIGHT_DEFAULT_TARGET;
    cfg = (power_config_t){.cable_ma = 3000};
    cfg.profiles[4] = (power_profile_t){
        .nominal_mv = 20000, .safe_mv = 20000, .board_ma = 3000,
        .efficiency_permille = 800, .continuous_mw = 60000, .system_mw = 2000,
        .warm_full_mw = 30000, .cool_full_mw = 32000, .warm_min = 3, .cool_min = 4,
        .boost_settle_ms = 50, .verified = true,
    };
    pd = (pd_status_t){
        .state = PD_INFERRED, .raw = {.address = 0x22, .protocol = 0x88, .current_50ma = 60},
        .available_ma = 3000, .floor_mv = 20000, .inferred_mv = 20000, .requested_mv = 20000,
        .caps = {.count = 1, .best = 1, .objects = {{.mv = 20000, .ma = 3000}}},
    };
}

static unsigned tick(void)
{
    now += POWER_TICK_MS;
    pd.sampled_ms = now;
    power_light_step(&ctrl, &cfg, &pd, t, now);
    const power_report_t *r = &ctrl.report;
    assert(r->state != POWER_BOARD_FAULT && r->warm == pins.warm && r->cool == pins.cool);
    assert(r->light.target.on == t.on && r->light.target.brightness_pct == t.brightness_pct);
    uint32_t mw;
    assert(power_check_pair(&r->limit, pins.warm, pins.cool, &mw));
    assert(mw == r->commanded_mw && mw <= r->limit.led_mw);
    return pins.warm + pins.cool;
}

static void advance(int ms)
{
    for (int i = 0; i < ms; i += POWER_TICK_MS) tick();
}

static void table(void)
{
    assert(light_selftest());
    init();
    assert(!t.on && t.brightness_pct == 50 && t.cct_k == 4000);
    assert(!light_change(&t, LIGHT_BRIGHTNESS, 0) && !light_change(&t, LIGHT_BRIGHTNESS, 101));
    assert(!light_change(&t, LIGHT_CCT, 2699) && !light_change(&t, LIGHT_CCT, 5001));
    assert(!light_change(&t, LIGHT_POWER, 2));
    assert(light_change(&t, LIGHT_BRIGHTNESS, 1) && light_change(&t, LIGHT_CCT, 2700));
    for (int i = 0; i < 1000; ++i) assert(light_change(&t, LIGHT_TOGGLE, 0));
    assert(!t.on && t.brightness_pct == 1 && t.cct_k == 2700);
    assert(!light_mix(&light_curve, 0, 4000, 3, 4).on);
    assert(!light_mix(&light_curve, NAN, 4000, 3, 4).on);
    assert(!light_mix(&light_curve, 50, 4000, 0, 0).on);
    light_curve_t calibrated = light_curve;
    calibrated.cool_flux = 2;
    assert(light_mix(&calibrated, 50, 4000, 3, 4).cool < light_mix(&light_curve, 50, 4000, 3, 4).cool);
    const int ks[] = {2700, 4000, 5000};
    for (unsigned i = 0; i < 3; ++i) {
        int k = ks[i], last = 0;
        double fraction = (1./2700 - 1./k)/(1./2700 - 1./5000);
        for (int pct = 1; pct <= 100; ++pct) {
            power_request_t req = light_mix(&light_curve, pct, k, 3, 4);
            power_limit_t l = power_limit(&cfg, &pd, req, 0);
            int sum = l.warm + l.cool, floor = i == 0 ? 3 : i == 1 ? 7 : 4;
            double expected = floor + (8192 - floor) * pow(pct / 100., 2.2);
            assert(sum > last && sum <= POWER_PERIOD && fabs(sum - expected) <= 1.01);
            assert((i != 0 || !l.cool) && (i != 2 || !l.warm));
            if (i == 1) assert(l.warm >= 3 && l.cool >= 4 && fabs(l.cool - fraction * sum) <= 1.1);
            last = sum;
            if (pct == 1 || pct == 5 || pct % 25 == 0)
                printf("%d K %3d%% -> %4u/%4u sum=%4d\n", k, pct, l.warm, l.cool, sum);
        }
    }
    puts("PASS defaults, range, 1000 toggles, flux, gamma and monotonicity");
}

static void trajectory(void)
{
    init();
    t.on = true;
    advance(460);
    assert(release == 410 && pins.en && !pins.warm && !pins.cool);
    assert(!tick() && ctrl.report.light.fading);
    int64_t start = now;
    unsigned prev = 0;
    for (int i = 1; i <= 35; ++i) {
        unsigned sum = tick();
        assert(sum >= prev);
        prev = sum;
        assert(fabs(ctrl.report.light.level_pct - 50. * i / 35) < 0.001);
        if (i % 5 == 0) printf("+%3d ms %.2f%% -> %u/%u\n",
                               i * 10, ctrl.report.light.level_pct, pins.warm, pins.cool);
    }
    assert(!ctrl.report.light.fading && now - start == 350);
    t.on = false;
    assert(tick() == prev);
    int64_t off_start = now;
    for (int i = 1; i <= 30; ++i) {
        if (i == 8) t.brightness_pct = 75;
        unsigned sum = tick();
        assert(sum <= prev && pins.en);
        prev = sum;
    }
    assert(!prev && last_zero == off_start + 300);
    assert(!tick() && !pins.en && en_low > last_zero && ctrl.report.light.target.brightness_pct == 75);
    printf("PASS EN @%lld settle, fade start @%lld, PWM zero @%lld, EN low @%lld ms\n",
           (long long)release, (long long)start, (long long)last_zero, (long long)en_low);
}

static void reverse_and_faults(void)
{
    init();
    t.on = true;
    advance(640);
    unsigned half = pins.warm + pins.cool;
    t.on = false;
    assert(half > 0 && tick() == half);
    advance(120);
    unsigned dim = pins.warm + pins.cool;
    t.on = true;
    assert(dim < half && tick() == dim);
    advance(100);
    assert(pins.warm + pins.cool > dim);
    pd.state = PD_REQUESTING;
    assert(!tick() && !pins.en && ctrl.report.light.waiting);
    assert(!tick() && power_off_confirmed(&ctrl.report, now));
    pd.state = PD_INFERRED;
    advance(400);
    assert(!pins.en);
    advance(60);
    assert(pins.en && !tick());
    advance(120);
    assert(pins.warm && pins.cool);
    pins.en = false;
    assert(!tick() && !pins.en && ctrl.report.state == POWER_EN_LOST);
    advance(900);
    assert(pins.en && pins.warm && pins.cool);
    cfg.profiles[4].verified = false;
    assert(!tick() && !pins.en && ctrl.report.light.target.brightness_pct == 50);
    advance(2000);
    assert(!pins.en);
    puts("PASS halfway reversals, PD loss and restart, EN loss, lost calibration");
}

static void limits(void)
{
    init();
    t.on = true;
    t.cct_k = 2700;
    t.brightness_pct = 100;
    advance(850);
    assert(pins.warm == 8191 && !pins.cool);
    t.cct_k = 5000;
    for (int i = 0; i < 21; ++i) assert(tick() > 7300);
    assert(pins.cool == 8191 && !pins.warm);
    t.cct_k = 4000;
    advance(250);
    cfg.profiles[4].continuous_mw = 21600;
    unsigned capped = tick();
    assert(capped < 4200 && capped > 3900 && ctrl.report.limit.reason == POWER_LIMITED);
    t.on = false;
    assert(abs((int)tick() - (int)capped) <= 2);
    advance(100);
    assert(pins.warm + pins.cool < capped);
    t.on = true;
    advance(450);
    assert(pins.warm + pins.cool == capped);
    cfg.profiles[4].continuous_mw = 2001;
    assert(!tick() && !pins.en);
    advance(1000);
    assert(!pins.en && !pins.warm && !pins.cool);
    puts("PASS full white crossfade, capped reversal, no subminimum pulse boost");
}

static void hints(void)
{
    init();
    advance(500);
    for (int i = 0; i < 400; ++i) {
        now += 10;
        pd.sampled_ms = now;
        bool pulse = (i >= 80 && i < 97) || (i >= 200 && i < 217);
        power_hint_step(&ctrl, &cfg, &pd, t, pulse, now);
        assert((pins.warm + pins.cool != 0) == pulse);
        assert(!ctrl.report.light.target.on && ctrl.report.commanded_mw <= ctrl.report.limit.led_mw);
    }
    assert(!tick() && !pins.en && !t.on);
    t.on = true;
    advance(800);
    unsigned w = pins.warm, c = pins.cool;
    now += 10;
    pd.sampled_ms = now;
    power_hint_step(&ctrl, &cfg, &pd, t, true, now);
    assert(!pins.warm && !pins.cool && ctrl.report.light.target.on);
    advance(500);
    assert(pins.warm == w && pins.cool == c);
    cfg.profiles[4].verified = false;
    power_hint_step(&ctrl, &cfg, &pd, t, true, now);
    assert(!pins.en && !pins.warm && !pins.cool);
    puts("PASS temporary hint, restore on/off, no hint output without budget");
}

int main(void)
{
    hints();
    table();
    trajectory();
    reverse_and_faults();
    limits();
}

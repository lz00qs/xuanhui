#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "power.h"

// Host fixture only. No GPIO/LEDC implementation is linked.
static board_feedback_t pins;
static bool fail_write, clamp;
static unsigned releases;

esp_err_t board_feedback(board_feedback_t *out) { *out = pins; return ESP_OK; }
esp_err_t board_read_en(bool *level) { *level = pins.en; return ESP_OK; }
esp_err_t board_off(void) { pins = (board_feedback_t){0}; return ESP_OK; }
esp_err_t board_release_en(void)
{
    assert(!pins.en && !pins.warm && !pins.cool);
    ++releases;
    pins.en = !clamp;
    return ESP_OK;
}
esp_err_t board_set_pwm(uint32_t w, uint32_t c)
{
    assert(pins.en && w < POWER_PERIOD && c < POWER_PERIOD && w + c <= POWER_PERIOD);
    assert(pins.warm + c <= POWER_PERIOD && pins.cool + w <= POWER_PERIOD);
    if (fail_write) return ESP_FAIL;
    pins.warm = w;
    pins.cool = c;
    return ESP_OK;
}

static const power_request_t mix = {.on = true, .brightness_pct = 82, .cct_k = 4100,
                                    .warm = 4096, .cool = 4096};
static power_config_t fixture(void)
{
    power_config_t cfg = {.cable_ma = 3000};
    const uint16_t rails[] = {5000, 9000, 12000, 15000, 20000};
    for (unsigned i = 0; i < POWER_PROFILE_COUNT; ++i) {
        cfg.profiles[i] = (power_profile_t){
            .nominal_mv = rails[i], .safe_mv = rails[i], .board_ma = 3000,
            .efficiency_permille = 800, .continuous_mw = 60000, .system_mw = 2000,
            .warm_full_mw = 30000, .cool_full_mw = 32000, .warm_min = 16, .cool_min = 24,
            .boost_settle_ms = 30, .verified = true,
        };
    }
    return cfg;
}

static pd_status_t source(uint16_t mv, uint16_t ma)
{
    return (pd_status_t){
        .state = PD_INFERRED, .raw = {.address = 0x22, .protocol = 0x88, .current_50ma = ma/50},
        .available_ma = ma, .floor_mv = mv, .inferred_mv = mv, .requested_mv = mv,
        .caps = {.count = 1, .best = 1, .objects = {{.mv = mv, .ma = ma}}},
    };
}

static void zero(power_limit_t l, power_reason_t reason)
{
    assert(l.reason == reason && !l.warm && !l.cool && !l.scale_ppm && !l.output_mw);
}

static void arithmetic(void)
{
    power_limit_t l;
    assert(power_selftest(&l));
    printf("PASS 12 V/2 A: %u mW in, %u mW LED, %u mW need, %u ppm, %u/%u counts\n",
           l.input_mw, l.led_mw, l.need_mw, l.scale_ppm, l.warm, l.cool);
    power_config_t cfg = fixture();
    pd_status_t pd = source(20000, 3000);
    l = power_limit(&cfg, &pd, mix, 0);
    assert(l.reason == POWER_OK && l.input_mw == 54000 && l.led_mw == 41600 &&
           l.warm == 4096 && l.cool == 4096 && l.scale_ppm == POWER_PPM);
    cfg.cable_ma = 2500;
    cfg.profiles[4].board_ma = 2300;
    cfg.profiles[4].safe_mv = 19000;
    l = power_limit(&cfg, &pd, mix, 0);
    assert(l.cap_ma == 2300 && l.input_mw == 39330);
    cfg.cable_ma = 1500;
    l = power_limit(&cfg, &pd, mix, 0);
    assert(l.cap_ma == 1500 && l.input_mw == 25650);
    cfg.profiles[4].continuous_mw = 20000;
    l = power_limit(&cfg, &pd, mix, 0);
    assert(l.input_mw == 20000 && l.led_mw == 14400);
    cfg.profiles[4].system_mw = 20000;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_NO_BUDGET);
    cfg.profiles[4].system_mw++;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_NO_BUDGET);
    puts("PASS 10% reserve, cable, board, voltage floor, continuous cap, zero and negative headroom");

    cfg = fixture();
    power_request_t r = mix;
    r.warm = 8192;
    r.cool = 0;
    l = power_limit(&cfg, &pd, r, 0);
    assert(l.warm == 8191 && !l.cool && l.output_mw <= 30000);
    r.warm = 0;
    r.cool = 8192;
    l = power_limit(&cfg, &pd, r, 0);
    assert(!l.warm && l.cool == 8191 && l.output_mw <= 32000);
    r.warm = 8192;
    l = power_limit(&cfg, &pd, r, 0);
    assert(l.reason == POWER_PHASE_LIMIT && l.warm == 4096 && l.cool == 4096);
    uint32_t mw;
    assert(!power_check_pair(&l, 4097, 4096, &mw));
    assert(!power_check_pair(&l, 1, 4096, &mw));
    r.warm = 15;
    r.cool = 23;
    zero(power_limit(&cfg, &pd, r, 0), POWER_MIN_PULSE);
    r.cool++;
    l = power_limit(&cfg, &pd, r, 0);
    assert(!l.warm && l.cool == 24 && l.reason == POWER_MIN_PULSE);
    r.warm++;
    assert(power_limit(&cfg, &pd, r, 0).warm == 16);
    cfg.profiles[4].continuous_mw = 2001;
    zero(power_limit(&cfg, &pd, r, 0), POWER_NO_BUDGET);
    cfg.profiles[4].continuous_mw = 2050;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_MIN_PULSE);
    puts("PASS warm, cool, 8191 endpoint, phase cap, minimum pulse equality and post-limit dead zone");
}

static void invalid_inputs(void)
{
    power_config_t cfg = fixture();
    pd_status_t pd = source(12000, 2000);
    zero(power_limit(&cfg, NULL, mix, 0), POWER_NO_PD);
    zero(power_limit(NULL, &pd, mix, 0), POWER_UNCALIBRATED);
    zero(power_limit(&cfg, &pd, mix, PD_STALE_MS), POWER_STALE);
    pd.sampled_ms = 1;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_STALE);
    pd = source(12000, 3050);
    zero(power_limit(&cfg, &pd, mix, 0), POWER_OVER_CURRENT);
    pd = source(12000, 0);
    zero(power_limit(&cfg, &pd, mix, 0), POWER_NO_PD);
    pd = source(12000, 2000);
    pd.raw.protocol |= PD_EPR;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_NO_PD);
    pd.raw.protocol = PD_ACTIVE;
    pd.caps.count = 8;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_NO_FLOOR);
    pd.caps.count = 1;
    pd.caps.outside_spr_guarantee = true;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_NO_FLOOR);
    pd = source(12000, 2000);
    for (int i = PD_STARTING; i <= PD_BOARD_ERROR; ++i) {
        if (i == PD_INFERRED) continue;
        pd.state = (pd_state_t)i;
        power_limit_t l = power_limit(&cfg, &pd, mix, 0);
        assert(!l.warm && !l.cool && !l.scale_ppm && !l.led_mw);
    }
    pd = source(12000, 2000);
    power_request_t r = mix;
    r.on = false;
    zero(power_limit(&cfg, &pd, r, 0), POWER_OFF);
    r = mix; r.warm = r.cool = 0;
    zero(power_limit(&cfg, &pd, r, 0), POWER_OFF);
    r = mix; r.warm = 8193;
    zero(power_limit(&cfg, &pd, r, 0), POWER_INVALID);
    r = mix; r.cct_k = 5500;
    zero(power_limit(&cfg, &pd, r, 0), POWER_INVALID);
    r = mix; r.brightness_pct = 101;
    zero(power_limit(&cfg, &pd, r, 0), POWER_INVALID);
    cfg.cable_ma = 0;
    zero(power_limit(&cfg, &pd, mix, 0), POWER_UNCALIBRATED);
    cfg = fixture();
#define XH_BAD(field, value) do { \
    cfg.profiles[2].field = (value); \
    zero(power_limit(&cfg, &pd, mix, 0), POWER_UNCALIBRATED); \
    cfg = fixture(); \
} while (0)
    XH_BAD(safe_mv, 0); XH_BAD(safe_mv, 12001); XH_BAD(board_ma, 0); XH_BAD(continuous_mw, 0);
    XH_BAD(efficiency_permille, 1001); XH_BAD(efficiency_permille, 0); XH_BAD(system_mw, 0);
    XH_BAD(warm_full_mw, 0); XH_BAD(cool_full_mw, 0); XH_BAD(verified, false);
    XH_BAD(warm_min, 0); XH_BAD(cool_min, POWER_PERIOD); XH_BAD(boost_settle_ms, 0);
#undef XH_BAD
    cfg.profiles[2].warm_full_mw = cfg.profiles[2].cool_full_mw = UINT32_MAX;
    r = mix; r.warm = r.cool = POWER_PERIOD;
    zero(power_limit(&cfg, &pd, r, 0), POWER_INVALID);
    puts("PASS incomplete, malformed, stale, over-limit, missing calibration and large integer inputs");
}

static void negotiation(void)
{
    // Feed two successive same-current source messages through the real PD parser.
    const char *frames[] = {"a1312c9101002cd102002cb10400b4779d96",
                            "a1332c9101002cd102002cb10400ffc2c1f6"};
    pd_machine_t m = {0};
    pd_sample_t s = {.address = 0x22, .protocol = 0x88, .current_50ma = 60};
    power_config_t cfg = fixture();
    for (int t = 0; t <= 900; t += 100) {
        const char *frame = frames[t > 200];
        for (size_t i = 0; frame[2*i]; ++i)
            assert(sscanf(frame + 2*i, "%2hhx", &s.caps[i]) == 1);
        uint16_t request = pd_step(&m, &s, t);
        if (t == 200) {
            assert(request == 15000);
            pd_write_result(&m, true, t);
        } else assert(!request);
        if (t < 600) assert(!power_limit(&cfg, &m.status, mix, t).led_mw);
    }
    assert(m.status.state == PD_AMBIGUOUS && m.status.floor_mv == 5000);
    cfg.profiles[3].system_mw = 3500;
    cfg.profiles[1].efficiency_permille = 700;
    power_limit_t l = power_limit(&cfg, &m.status, mix, 900);
    assert(l.input_mw == 13500 && l.led_mw == 7000 && l.warm == l.cool && l.warm);
    cfg.profiles[1].verified = false;
    zero(power_limit(&cfg, &m.status, mix, 900), POWER_UNCALIBRATED);
    pd_step(&m, NULL, 1000);
    zero(power_limit(&cfg, &m.status, mix, 1000), POWER_NO_PD);
    puts("PASS PD frame, 5/9/15 V ambiguity, worst-case envelope, missing row and I2C loss");
}

static uint32_t random_state = 0x450f171a;
static uint32_t draw(uint32_t bound)
{
    random_state = random_state * 1664525u + 1013904223u;
    return random_state % bound;
}

static void sweep(void)
{
    power_config_t cfg = fixture();
    pd_status_t pd = source(12000, 2000);
    power_profile_t *p = &cfg.profiles[2];
    for (unsigned i = 0; i < 100000; ++i) {
        power_request_t r = mix;
        r.warm = draw(8193);
        r.cool = draw(8193);
        r.brightness_pct = 1 + draw(100);
        r.cct_k = 2700 + draw(2301);
        p->safe_mv = 10000 + draw(2001);
        p->continuous_mw = 1 + draw(24000);
        p->system_mw = 1 + draw(4000);
        p->efficiency_permille = 1 + draw(1000);
        p->warm_full_mw = 1 + draw(60000);
        p->cool_full_mw = 1 + draw(60000);
        p->warm_min = 1 + draw(300);
        p->cool_min = 1 + draw(300);
        power_limit_t l = power_limit(&cfg, &pd, r, 0);
        unsigned in = p->safe_mv * 18U / 10;
        if (in > p->continuous_mw) in = p->continuous_mw;
        unsigned budget = in <= p->system_mw ? 0 : (in - p->system_mw) * p->efficiency_permille / 1000;
        assert(l.input_mw == in && l.led_mw == budget);
        assert(l.warm <= r.warm && l.cool <= r.cool && l.scale_ppm <= POWER_PPM);
        assert(l.warm + l.cool <= POWER_PERIOD && l.warm <= 8191 && l.cool <= 8191);
        assert((!l.warm || l.warm >= p->warm_min) && (!l.cool || l.cool >= p->cool_min));
        unsigned cost = l.warm * p->warm_full_mw + l.cool * p->cool_full_mw;
        assert(cost <= budget * POWER_PERIOD && l.output_mw == (cost + 8191) / 8192);
        // Independent floating point reference, including the one-period cap.
        double need = (r.warm * p->warm_full_mw + r.cool * p->cool_full_mw) / 8192.0;
        double k = need > budget ? budget / need : 1.0;
        if ((r.warm + r.cool) * k > 8192.0) k = 8192.0 / (r.warm + r.cool);
        unsigned w = (unsigned)(r.warm * k + 1e-9);
        unsigned b = (unsigned)(r.cool * k + 1e-9);
        assert(l.warm == (w < p->warm_min ? 0 : w > 8191 ? 8191 : w));
        assert(l.cool == (b < p->cool_min ? 0 : b > 8191 ? 8191 : b));
    }
    puts("PASS 100000 deterministic reference comparisons, rounding, phase and pulse constraints");
}

static void tick(power_control_t *c, power_config_t *cfg, pd_status_t *pd,
                 power_request_t req, int t)
{
    pd->sampled_ms = t;
    power_step(c, cfg, pd, req, t);
    uint32_t mw;
    assert(power_check_pair(&c->report.limit, pins.warm, pins.cool, &mw));
    assert(mw == c->report.commanded_mw && (pins.en || (!pins.warm && !pins.cool)));
    assert(c->report.request.brightness_pct == req.brightness_pct &&
           c->report.request.cct_k == req.cct_k && c->report.request.on == req.on);
}

static void ramp(void)
{
    power_control_t c = {0};
    power_config_t cfg = fixture();
    pd_status_t pd = source(12000, 2000);
    unsigned old = 0;
    for (int t = 0; t <= 700; t += 10) {
        tick(&c, &cfg, &pd, mix, t);
        assert(pins.en == (t >= 400));
        if (t < 430) assert(!pins.warm && !pins.cool);
        assert(pins.warm == pins.cool && pins.warm >= old && pins.warm <= old + POWER_SLEW_COUNTS);
        old = pins.warm;
    }
    assert(old == 2071 && c.report.state == POWER_RUNNING);
    cfg.cable_ma = 1000;
    tick(&c, &cfg, &pd, mix, 710);
    unsigned low = pins.warm;
    assert(low < old && low > 0);
    cfg.cable_ma = 3000;
    for (int t = 720; t < 1120; t += 10) {
        tick(&c, &cfg, &pd, mix, t);
        assert(pins.warm == low && pins.cool == low);
    }
    tick(&c, &cfg, &pd, mix, 1120);
    assert(pins.warm == low + POWER_SLEW_COUNTS);
    pd.state = PD_REQUESTING;
    tick(&c, &cfg, &pd, mix, 1130);
    assert(!pins.en && !power_off_confirmed(&c.report, 1130));
    power_step(&c, &cfg, &pd, mix, 1140);
    assert(power_off_confirmed(&c.report, 1130) && !power_off_confirmed(&c.report, 1120));
    pd = source(5000, 3000);
    for (int t = 1150; t <= 1800; t += 10) {
        tick(&c, &cfg, &pd, mix, t);
        if (t < 1550) assert(!pins.en);
    }
    assert(pins.warm && pins.warm < old);
    power_step(&c, &cfg, &pd, mix, 2600);
    assert(!pins.en && !pins.warm && c.report.limit.reason == POWER_STALE);
    puts("PASS stable delay, immediate downgrade, recovery hysteresis, off acknowledgement and expiry");
}

static void faults(void)
{
    power_control_t c = {0};
    pd_status_t pd = source(12000, 2000);
    power_config_t cfg = fixture();
    cfg.profiles[2].warm_min = cfg.profiles[2].cool_min = 400;
    for (int t = 0; t <= 600; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(pins.warm);
    pins.en = false;
    clamp = true;
    tick(&c, &cfg, &pd, mix, 610);
    assert(c.report.state == POWER_EN_LOST && !pins.warm && !pins.cool);
    unsigned old = releases;
    for (int t = 620; t < 1110; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(releases == old);
    tick(&c, &cfg, &pd, mix, 1110);
    assert(releases == old + 1 && !pins.en);
    tick(&c, &cfg, &pd, mix, 1120);
    assert(c.retry_after == 2120);
    clamp = false;
    for (int t = 1130; t <= 2400; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(releases == old + 2 && pins.en && pins.warm);
    pd = source(9000, 3000);
    tick(&c, &cfg, &pd, mix, 2410);
    assert(!pins.en && !pins.warm && !pins.cool);
    for (int t = 2420; t <= 3100; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(pins.en && pins.warm);
    pd.state = PD_IO_ERROR;
    tick(&c, &cfg, &pd, mix, 3110);
    assert(!pins.en && !pins.warm && !pins.cool);
    pd = source(9000, 3000);
    fail_write = true;
    for (int t = 3120; t <= 3700; t += 10) tick(&c, &cfg, &pd, mix, t);
    fail_write = false;
    for (int t = 3710; t <= 4600; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(c.report.state == POWER_BOARD_FAULT && !pins.en);
    puts("PASS EN clamp, backoff, large minimum pulse, supply swap, I2C loss and latched write fault");
}

static void blocked_output(void)
{
    power_control_t c = {0};
    power_config_t cfg = {0};
    pd_status_t pd = source(5000, 3000);
    unsigned before = releases;
    // Even a nonzero user request cannot bypass an empty field calibration.
    for (int t = 0; t < 1000; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(releases == before && !pins.en && c.report.limit.reason == POWER_UNCALIBRATED);
    cfg = fixture();
    pd.state = PD_UNPROVEN;
    pd.floor_mv = pd.inferred_mv = 0;
    for (int t = 1000; t < 2000; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(releases == before && !pins.en && c.report.limit.reason == POWER_NO_FLOOR);
    pd = source(12000, 2000);
    for (int t = 2000; t < 2700; t += 10) tick(&c, &cfg, &pd, mix, t);
    assert(pins.en && pins.warm);
    pd = source(20000, 5000);
    tick(&c, &cfg, &pd, mix, 2700);
    assert(!pins.en && !pins.cool && !pins.warm && c.report.limit.reason == POWER_OVER_CURRENT);
    pins.cool = 1; // Unexpected nonzero register after shutdown.
    tick(&c, &cfg, &pd, mix, 2710);
    assert(c.report.state == POWER_BOARD_FAULT && !pins.cool);
    pd.state = PD_REQUESTING;
    tick(&c, &cfg, &pd, mix, 2720);
    assert(!power_off_confirmed(&c.report, 2720));
    puts("PASS nonzero request while uncalibrated, no floor, 5 A revocation and readback fault");
}

static void transitions(void)
{
    power_control_t c = {0};
    pd_status_t pd = source(20000, 3000);
    power_config_t cfg = fixture();
    power_request_t r = mix;
    r.warm = POWER_PERIOD; r.cool = 0;
    for (int t = 0; t <= 1200; t += 10) tick(&c, &cfg, &pd, r, t);
    assert(pins.warm == 8191 && !pins.cool);
    r.warm = 0; r.cool = POWER_PERIOD;
    tick(&c, &cfg, &pd, r, 1210);
    assert(!pins.warm && !pins.cool);
    tick(&c, &cfg, &pd, r, 1220);
    assert(!pins.warm && pins.cool);
    for (int t = 1230; t < 101230; t += 10) {
        r.warm = draw(8193);
        r.cool = draw(8193);
        tick(&c, &cfg, &pd, r, t);
        assert(c.report.state != POWER_BOARD_FAULT);
    }
    r.on = false;
    tick(&c, &cfg, &pd, r, 101230);
    assert(!pins.en && !pins.warm && !pins.cool);
    puts("PASS opposite-channel transitions, 10000 rapid mixes, every intermediate pair bounded");
}

int main(void)
{
    arithmetic();
    invalid_inputs();
    negotiation();
    sweep();
    ramp();
    faults();
    transitions();
    blocked_output();
    return 0;
}

#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "lamp-control.h"
#include "pdm.h"

static lamp_control_t sample;
static power_control_t ctl;
static wheel_t key;
static light_target_t target;
static lamp_input_t input;
static pd_status_t pd;
static board_feedback_t pins;
static int64_t now, deadline, enabled;
static bool freeze, fail_watch, fail_feedback;
static bool updating;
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
esp_err_t board_set_pdm(pdm_plan_t p)
{
    assert(pins.en && deadline > now && now - enabled >= 500 && pdm_valid(p));
    assert(pdm_peak(p, true) + pins.cool <= ctl.report.sample_pwm_cap);
    assert(pdm_peak(p, false) + pins.warm <= ctl.report.sample_pwm_cap);
    pins.pdm.plan = p;
    pins.warm = p.weak_warm ? BENCH_MIN_COUNTS : p.total - BENCH_MIN_COUNTS;
    pins.cool = p.total - pins.warm;
    return ESP_OK;
}
esp_err_t board_set_pwm(uint32_t w, uint32_t c)
{
    assert(pins.en && deadline > now && now - enabled >= 500);
    unsigned cap = ctl.report.sample_pwm_cap;
    assert(w + c <= cap && w + pins.cool <= cap && pins.warm + c <= cap);
    assert((!w || w >= BENCH_MIN_COUNTS) && (!c || c >= BENCH_MIN_COUNTS));
    pins.pdm.plan = (pdm_plan_t){0};
    pins.warm = w;
    pins.cool = c;
    return ESP_OK;
}

static void tick(unsigned keys, unsigned elapsed)
{
    now += elapsed;
    if (!freeze) pd.sampled_ms = now;
    if (updating) wheel_cancel(&key);
    wheel_scan(&key, &target, keys, now);
    lamp_control_mode_t mode = keys & BOARD_BOOT ? SAMPLE_STOP :
                             updating ? SAMPLE_OTA_PAUSE : SAMPLE_NORMAL;
    if (!lamp_control_step(&sample, &ctl, &pd, target, input, mode, now)) {
        light_change(&target, LIGHT_POWER, 0);
        wheel_cancel(&key);
    }
    assert(now < deadline || !deadline);
    assert(pins.en == !!deadline);
    if (!pins.en) assert(!total());
}
static void run(unsigned keys, unsigned ms)
{
    for (unsigned i = 0; i < ms; i += 10) tick(keys, 10);
}
static void tap(unsigned keys)
{
    run(keys, 130);
    run(0, 60);
}
static void init(void)
{
    now = deadline = 0;
    freeze = fail_watch = fail_feedback = updating = false;
    sample = (lamp_control_t){0};
    ctl = (power_control_t){0};
    pins = (board_feedback_t){0};
    key = (wheel_t){0};
    target = (light_target_t){.brightness_pct = 57, .cct_k = 4060};
    input = (lamp_input_t){.full_mw = 25000, .idle_mw = 1000};
    pd = (pd_status_t){.state = PD_AMBIGUOUS, .available_ma = 3000,
        .requested_mv = 20000, .floor_mv = 5000,
        .raw = {.address=0x22, .protocol=0x88, .current_50ma=60,
            .caps={0xa1,0x67,0x2c,0x91,0x81,0x08,0x2c,0xd1,0x02,0x00,0x2c,0xb1,0x04,0x00,
                   0x2c,0x41,0x06,0x00,0x3c,0x32,0xdc,0xc0,0x3c,0x2d,0xa4,0xc1,0x57,0xbc,0xf4,0x7e}}};
    assert(pd_decode(pd.raw.caps, sizeof(pd.raw.caps), &pd.caps));
    run(WHEEL_MIDDLE, 2000);
    run(0, 300);
    assert(!target.on && !pins.en);
}
static void start(void)
{
    init();
    tap(WHEEL_MIDDLE);
    assert(target.on && pins.en && !total());
    run(0, 420);
    assert(!total());
    run(0, 600);
    assert(total() && pins.warm && pins.cool);
}

static void ota_pause(void)
{
    start();
    unsigned before = total();
    updating = true;
    run(0, 150);
    assert(target.on && pins.en && total() && total() < before);
    assert(!power_output_off(&ctl.report));
    run(0, 250);
    assert(target.on && power_output_off(&ctl.report) && !deadline);
    tap(WHEEL_LEFT);
    assert(target.on && target.brightness_pct == 57 && !pins.en);
    updating = false;
    run(0, 1000);
    assert(target.on && pins.en && total() == before);

    for (unsigned fault = 0; fault < 3; ++fault) {
        start();
        updating = true;
        run(0, fault == 0 ? 100 : 400);
        if (fault == 2) run(BOARD_BOOT, 10);
        else {
            pd.state = PD_IO_ERROR;
            run(0, 10);
            pd.state = PD_AMBIGUOUS;
        }
        updating = false;
        run(0, 3000);
        assert(!target.on && power_output_off(&ctl.report));
    }
    init();
    pd.raw.caps[18] ^= 1;
    tap(WHEEL_MIDDLE);
    assert(target.on && !pins.en);
    updating = true;
    run(0, 2000);
    updating = false;
    run(0, 1000);
    assert(!target.on && power_output_off(&ctl.report));
    puts("PASS OTA fade and physical off, resume, key quarantine, supply loss and SW1 prevent relight");
}

// The live 65 W adapter offers 20 V / 3.25 A. The 3 A selector chooses
// 15 V / 3 A instead. C34 measured about 15 V with the boost off.
static const char *adapter_65w = "a1672c91010a2cd102002cc103002cb10400454106004122a4c13b935c9d";

static pd_status_t negotiate(const char *hex, unsigned mv, unsigned ma)
{
    pd_sample_t raw = {.address = 0x22, .protocol = 0x88, .current_50ma = 20};
    assert(strlen(hex) % 2 == 0 && strlen(hex) <= 2 * PD_CAP_BYTES);
    for (unsigned i = 0; hex[2*i]; ++i)
        assert(sscanf(hex + 2*i, "%2hhx", &raw.caps[i]) == 1);
    pd_machine_t m = {0};
    assert(!pd_step(&m, &raw, 100) && !pd_step(&m, &raw, 200));
    assert(pd_step(&m, &raw, 300) == mv);
    pd_write_result(&m, true, 300);
    raw.current_50ma = ma / 50;
    for (int t = 400; t <= 2200; t += 100) assert(!pd_step(&m, &raw, t));
    assert(m.status.requested_mv == mv && m.status.available_ma == ma);
    return m.status;
}

static void source_threshold(void)
{
    // Remaining rows are synthetic SPR capability frames with independent CRCs.
    const struct { const char *hex; unsigned mv, ma, mw; } cases[] = {
        {adapter_65w, 15000, 3000, 45000},
        {"a1212c9101002cc103007ff9044d", 12000, 3000, 36000},
        {"a1212c910100f0b00400fe6bf43b", 15000, 2400, 36000},
        {"a1212c910100b4400600c6b570a8", 20000, 1800, 36000},
        {"a1212c910100e1400600564aa354", 20000, 2250, 45000},
        {"a1212c910100b64006004d7d7902", 20000, 1800, 36000}, // PDO 1820 mA
        {"a1212c9101002bc10300c6c1d3d0", 12000, 3000, 35880}, // PDO 2990 mA
        {"a1212c910100ebb0040060bbecbc", 15000, 2350, 35250},
        {"a1212c910100b34006007f8da735", 20000, 1800, 35800}, // PDO 1790 mA
        {"a1212c9101002cd102004e6b3948", 9000, 3000, 27000},
    };
    for (unsigned i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        init();
        pd = negotiate(cases[i].hex, cases[i].mv, cases[i].ma);
        if (i == 0) {
            assert(pd.caps.best == 4 && pd.caps.objects[4].filter == PDO_OVER_CURRENT);
            assert(pd.state == PD_AMBIGUOUS);
        }
        if (i == 1) pd.raw.address = 0x23;
        bool allowed = cases[i].mv >= 12000;
        run(0, 1500);
        assert(!ctl.report.sample_source_ready && !pins.en);
        run(0, 10);
        assert(ctl.report.sample_offer_mw == cases[i].mw);
        assert(ctl.report.sample_source_ready == allowed && !pins.en);
        tap(WHEEL_MIDDLE);
        run(0, 1100);
        assert(target.on == allowed && pins.en == allowed && !!total() == allowed);
        if (!allowed) assert(ctl.report.limit.reason == POWER_SAMPLE_SOURCE);
    }
    // A recognized lower fixed PDO unloads first, then resumes under the new cap.
    init();
    input = (lamp_input_t){.full_mw = 48000, .idle_mw = 2000};
    target.brightness_pct = 100;
    run(0, 10);
    tap(WHEEL_MIDDLE);
    run(0, 1100);
    assert(total() == 8192);
    pd_status_t old = pd;
    assert(ctl.report.sample_offer_mw == 60000);
    pd = negotiate(adapter_65w, 15000, 3000);
    run(0, 10);
    assert(target.on && !pins.en && !total());
    run(0, 2800);
    unsigned cap = UINT64_C(38500) * 8192 / 46000;
    assert(ctl.report.sample_source_ready && target.brightness_pct == 100 && target.on && pins.en);
    assert(ctl.report.sample_budget_mw == 40500 && ctl.report.sample_pwm_cap == cap);
    assert(total() == cap || total() + 1 == cap);
    assert(ctl.report.limit.reason == POWER_LAMP_INPUT_LIMITED);
    for (unsigned color = 2700; color <= 5000; color += 100) {
        target.cct_k = color;
        run(0, 250);
        assert(pins.en && total() <= cap);
    }
    pd = negotiate(cases[9].hex, 9000, 3000);
    run(0, 10);
    assert(!pins.en && !total());
    run(0, 5100);
    assert(!target.on);
    pd = old;
    pd.state = PD_UNPROVEN; // Same-current source without a changed message ID
    run(0, 2000);
    assert(ctl.report.sample_source_ready && !pins.en && !target.on);
    tap(WHEEL_MIDDLE);
    run(0, 1000);
    assert(pins.en && total());
    init();
    input = (lamp_input_t){0};
    tap(WHEEL_MIDDLE);
    run(0, 1200);
    assert(!pins.en && !target.on && ctl.report.limit.reason == POWER_LAMP_INPUT_UNSET);
    puts("PASS configured lamp, sub-36 W fixed offers, maintenance rail, and downgrade to calculated cap");
}

static void invalid_sources(void)
{
    for (int i = 0; i < 13; ++i) {
        init();
        pd = negotiate(adapter_65w, 15000, 3000);
        switch (i) {
        case 0: pd.caps.best = 0; break;
        case 1: pd.caps.best = 7; break;
        case 2: pd.caps.count = 8; break;
        case 3: pd.caps.objects[3].filter = PDO_NOT_FIXED; break;
        case 4: pd.caps.objects[3].ma = 3010; break;
        case 5: pd.requested_mv = 20000; break;
        case 6: pd.raw.protocol |= PD_EPR; break;
        case 7: pd.raw.current_50ma = 61; break;
        case 8: pd.state = PD_FALLBACK; break;
        case 9: pd.caps.outside_spr_guarantee = true; break;
        case 10: pd.available_ma = 2500; pd.raw.current_50ma = 50; break;
        case 11: pd.inferred_mv = 5000; break;
        case 12: pd.raw.protocol = 0; break;
        }
        run(0, 1600);
        tap(WHEEL_MIDDLE);
        run(0, 1200);
        assert(!pins.en && !total() && !target.on && !ctl.report.sample_offer_mw);
    }
    puts("PASS reject invalid index, non-fixed or mismatched request, overcurrent, fallback and stale protocol");
}

static void smooth_hold(unsigned side)
{
    start();
    unsigned first_peak = 0, repeat_peak = 0, changes = 0;
    for (int i = 0; i < 200; ++i) {
        unsigned before = total();
        run(side, 10);
        unsigned delta = side == WHEEL_LEFT ? before - total() : total() - before;
        if (i < 3) assert(!delta); // Debounce.
        else assert(delta && delta <= 16);
        if (i < 40) {
            if (delta > first_peak) first_peak = delta;
        } else {
            if (delta > repeat_peak) repeat_peak = delta;
            if (delta) ++changes;
        }
    }
    assert(changes == 160 && key.report.repeats == 20);
    assert(target.brightness_pct == (side == WHEEL_LEFT ? 32 : 82));
    run(0, 40);
    assert(ctl.report.light.level_pct == target.brightness_pct && !ctl.report.light.fading);
    printf("PASS 57%% -> %u%%, initial peak %u, %u/160 changing frames, repeat peak %u counts\n",
           target.brightness_pct, first_peak, changes, repeat_peak);
}

static void release_and_reverse(void)
{
    // Release at every phase of a repeat. No extra step or delayed jump.
    for (int phase = 0; phase < WHEEL_STEP_MS; phase += 10) {
        start();
        run(WHEEL_LEFT, 410 + phase);
        assert(target.brightness_pct == 51 && ctl.report.light.fading);
        run(0, 40);
        assert(ctl.report.light.level_pct == 51 && !ctl.report.light.fading);
        unsigned level = total();
        run(0, 300);
        assert(total() == level && key.report.repeats == 1);
    }
    start();
    unsigned base = total();
    run(WHEEL_LEFT, 100);
    assert(ctl.report.light.level_pct > 52 && total() < base);
    run(0, 40);
    run(WHEEL_RIGHT, 30);
    unsigned turn = total();
    run(WHEEL_RIGHT, 10);
    assert(total() > turn && total() - turn <= 16);
    run(0, 90);
    assert(total() == base && !ctl.report.light.fading);
    run(WHEEL_RIGHT, 620);
    assert(ctl.report.light.fading);
    run(BOARD_BOOT, 10);
    assert(!pins.en && !total() && !target.on && !target.brightness_until_ms);
    puts("PASS all repeat release phases, rapid tap reversal, emergency stop during ramp");
}

static void full_sweep(void)
{
    start();
    run(WHEEL_LEFT, 5000);
    run(0, 50);
    assert(ctl.report.light.level_pct == 1 && total() > 0);
    for (unsigned pass = 0; pass < 2; ++pass) {
        unsigned side = pass ? WHEEL_LEFT : WHEEL_RIGHT;
        for (int i = 0; i < 820; ++i) {
            // Deliberately vary sample intervals across repeat boundaries.
            unsigned before = total();
            tick(side, i % 2 ? 7 : 13);
            unsigned delta = pass ? before - total() : total() - before;
            assert(delta <= 24 && total() && pins.en);
            if (i >= 4 && i < 790) assert(delta > 0);
        }
        assert(ctl.report.light.level_pct == (pass ? 1 : 100));
        unsigned last = total();
        run(0, 50);
        assert(total() == last && !ctl.report.light.fading);
        if (!pass) assert(last == 8192 && ctl.report.peak_total == 8192);
    }
    puts("PASS 1 -> 100 -> 1 under 7/13 ms scan jitter, no reversal or endpoint drift");
}

static void colour_sweep(unsigned pct, unsigned max_flat)
{
    start();
    light_change(&target, LIGHT_BRIGHTNESS, pct);
    light_change(&target, LIGHT_CCT, LIGHT_WARM_K);
    run(0, 500);
    unsigned sum = total(), worst = 0, retries = 0;
    assert(!pins.cool && pins.warm == sum);
    bool needs_headroom = sum + BENCH_MIN_COUNTS > BENCH_MAX_TOTAL;
    for (int dir = 1; dir >= -1; dir -= 2) {
        unsigned flat = 0;
        run(WHEEL_MIDDLE, WHEEL_LONG_MS);
        for (int i = 0; i <= 460; ++i) {
            unsigned before = ctl.report.cool;
            tick(WHEEL_MIDDLE, 10);
            if (lamp_control_latch_pending(&ctl.report)) {
                assert(needs_headroom && total() < sum);
                tick(WHEEL_MIDDLE, 1);
                ++retries;
                assert(!lamp_control_latch_pending(&ctl.report));
            }
            assert(ctl.report.light.cct_k == target.cct_k);
            assert(ctl.report.light.level_pct == pct && total() <= sum && sum - total() <= 34);
            if (dir > 0) assert(ctl.report.cool >= before);
            else assert(ctl.report.cool <= before);
            flat = ctl.report.cool == before ? flat + 1 : 0;
            if (flat > worst) worst = flat;
        }
        assert(target.cct_k == (dir > 0 ? LIGHT_COOL_K : LIGHT_WARM_K));
        assert(total() == sum && (dir > 0 ? !pins.warm : !pins.cool));
        run(0, 100);
        assert(total() == sum && key.report.taps == 1); // Only the initial power-on tap.
    }
    assert(worst <= max_flat && retries == (needs_headroom ? 4 : 0));
    assert(ctl.report.latch_checks >= retries && (!retries || ctl.report.latch_max_ms >= 1));
    printf("PASS %u%% bidirectional CCT, longest unchanged run %u ms, %u early latch checks\n",
           pct, worst * 10, retries);
}

static void colour_interrupted(void)
{
    for (int i = 0; i < 3; ++i) {
        start();
        light_change(&target, LIGHT_BRIGHTNESS, 100);
        light_change(&target, LIGHT_CCT, LIGHT_WARM_K);
        run(0, 500);
        run(WHEEL_MIDDLE, WHEEL_LONG_MS + 10);
        assert(lamp_control_latch_pending(&ctl.report));
        if (i == 0) pd.requested_mv = 5000;
        if (i == 1) pins.warm = 8192; // The old, unreduced command is still latched.
        tick(i == 2 ? BOARD_BOOT : WHEEL_MIDDLE, 1);
        assert(!pins.en && !total() && !target.on && !lamp_control_latch_pending(&ctl.report));
    }
    puts("PASS PD loss, stale latch and BOOT between the two endpoint updates");
}

static void colour_map(void)
{
    const unsigned pulse = BENCH_MIN_COUNTS;
    light_control_t c = {.range = {.base = XH_LAMP_CURVE_BASE_COUNTS, .ceiling = BENCH_MAX_TOTAL}};
    light_control_t old = c;
    light_target_t t = {.on = true, .follow_pct = true, .follow_cct = true,
                        .brightness_pct = 1, .cct_k = LIGHT_WARM_K};
    light_tick(&c, t, 0, true, pulse, pulse, 0);
    light_tick(&old, t, 0, true, 132, 132, 0);
    int64_t time = LIGHT_ON_MS;
    for (t.brightness_pct = 1; t.brightness_pct <= 100; ++t.brightness_pct) {
        unsigned sum = 0, last = 0, pairs = 0;
        unsigned from_warm = 0, to_cool = 0, max_inside = 0;
        t.cct_k = LIGHT_WARM_K;
        power_request_t original = light_tick(&old, t, time, true, 132, 132, 0);
        for (t.cct_k = LIGHT_WARM_K; t.cct_k <= LIGHT_COOL_K; ++t.cct_k) {
            power_request_t r = light_tick(&c, t, time++, true, pulse, pulse, sum);
            if (t.cct_k == LIGHT_WARM_K) {
                assert(!r.cool);
                sum = r.warm;
                assert(sum == original.warm);
            } else if (t.cct_k == LIGHT_COOL_K) assert(!r.warm);
            else {
                if (r.warm && r.cool && (r.warm < pulse || r.cool < pulse))
                    assert(pdm_valid(pdm_plan(r.warm, r.cool)));
                if (r.warm && r.cool && r.cool != last) ++pairs;
            }
            assert(r.cool >= last && r.warm + r.cool == sum && sum <= 8192);
            // Separate the off-to-minimum transition from quantization within
            // the mix. A constant total alone cannot detect visible colour jumps.
            unsigned delta = r.cool - last;
            if (t.cct_k == LIGHT_WARM_K + 1) from_warm = delta;
            else if (t.cct_k == LIGHT_COOL_K) to_cool = delta;
            else if (delta > max_inside) max_inside = delta;
            if (t.brightness_pct == 79 && t.cct_k == 3255)
                assert(sum == 5552 && r.cool == 2058);
            last = r.cool;
        }
        if (t.brightness_pct == 1 || t.brightness_pct == 100) {
            printf("CCT %u%%: first / max interior / last step per K = %u / %u / %u of %u counts\n",
                   t.brightness_pct, from_warm, max_inside, to_cool, sum);
        }
        if (t.brightness_pct == 1) {
            assert(sum == 342 && pairs == 209);
            assert(!from_warm && !to_cool && max_inside <= 6);
            printf("PASS 1%%, %u total counts, %u distinct two-channel splits\n", sum, pairs);
        }
    }
    puts("PASS 100 levels x 2301 K, monotonic mix, same total, pulse floors, pure endpoints");
}

static void low_level(void)
{
    // Exercise the actual sample configuration, including a cold start and
    // the PWM limiter. Both channels must be able to reach the new minimum.
    init();
    light_change(&target, LIGHT_BRIGHTNESS, 1);
    light_change(&target, LIGHT_CCT, 2720);
    tap(WHEEL_MIDDLE);
    run(0, 1000);
    assert(pins.warm == 260 && pins.cool == 82 && pins.pdm.plan.density == 1);
    pins.warm = 342;
    pins.cool = 0;
    run(0, 100);
    assert(ctl.report.state == POWER_RUNNING && ctl.report.cool == 5);
    light_change(&target, LIGHT_CCT, 3255);
    run(0, 200);
    assert(pins.warm == 215 && pins.cool == 127 && !pins.pdm.plan.density);
    light_change(&target, LIGHT_CCT, 4940);
    run(0, 200);
    assert(pins.warm == 82 && pins.cool == 260 && pins.pdm.plan.density == 1);
    assert(ctl.report.min_warm == 82 && ctl.report.min_cool == 82);
    tap(WHEEL_MIDDLE);
    run(0, 400);
    assert(!pins.en && !total());
    puts("PASS 1% start, cold PDM -> 215/127 -> warm PDM, off");
}

static void density_trips(void)
{
    for (int failure = 0; failure < 4; ++failure) {
        init();
        light_change(&target, LIGHT_BRIGHTNESS, 1);
        light_change(&target, LIGHT_CCT, 2860);
        tap(WHEEL_MIDDLE);
        run(0, 1000);
        assert(pins.pdm.plan.density == 8 && pins.en && total() == 342);
        if (failure == 0) pd.requested_mv = 5000;
        if (failure == 1) pins.warm++; // Non-complementary latch
        if (failure == 2) pins.pdm.plan.density = 7;
        tick(failure == 3 ? BOARD_BOOT : 0, 10);
        assert(!target.on && !pins.en && !total() && !pins.pdm.plan.density && !deadline);
        pd.requested_mv = 20000;
        run(0, 3000);
        assert(!pins.en && !total() && !target.on);
    }
    puts("PASS PDM source loss, unpaired latch, density mismatch, SW1 and no auto-restart");
}

static void hint_ticks(unsigned count)
{
    while (count--) {
        now += POWER_TICK_MS;
        if (!freeze) pd.sampled_ms = now;
        sample.hint_pct = SW1_HINT_PCT;
        lamp_control_step(&sample, &ctl, &pd, target, input, SAMPLE_HINT, now);
        assert(total() <= 603 && (!deadline || now < deadline));
    }
}

static void hint_protection(void)
{
    for (unsigned fault = 0; fault < 6; ++fault) {
        init();
        input = (lamp_input_t){0};
        run(0, 100);
        assert(!ctl.report.sample_pwm_cap && !ctl.report.sample_source_ready);
        hint_ticks(200);
        assert(!total());
        hint_ticks(1);
        assert(total() == 603 && pins.en && deadline && !target.on);
        switch (fault) {
        case 0: pd.state = PD_IO_ERROR; break;
        case 1: fail_feedback = true; break;
        case 2: fail_watch = true; break;
        case 3: freeze = true; break;
        case 4: now += 90; break;
        case 5: pins.warm ^= 1; break;
        }
        hint_ticks(32);
        assert(!total() && !pins.en && !deadline);
        freeze = fail_watch = fail_feedback = false;
        pd.state = PD_AMBIGUOUS;
        hint_ticks(250);
        assert(!total() && !pins.en && !deadline);
    }
    init();
    input = (lamp_input_t){.full_mw = 1000000, .idle_mw = 10000};
    hint_ticks(250);
    unsigned cap = lamp_pwm_cap(input, ctl.report.sample_budget_mw);
    assert(total() <= cap && total() + 1 >= cap && cap < 603);
    run(0, 10);
    assert(!total() && !pins.en && !deadline);
    puts("PASS indicator admission, configured cap, stale PD, EN guard and latched output faults");
}

int main(void)
{
    hint_protection();
    ota_pause();
    source_threshold();
    invalid_sources();
    smooth_hold(WHEEL_LEFT);
    smooth_hold(WHEEL_RIGHT);
    release_and_reverse();
    full_sweep();
    low_level();
    density_trips();
    colour_sweep(1, 14);
    colour_sweep(5, 11);
    colour_sweep(10, 8);
    colour_sweep(25, 4);
    colour_sweep(50, 3);
    colour_sweep(79, 1);
    colour_sweep(98, 1);
    colour_sweep(99, 1);
    colour_sweep(100, 1);
    colour_interrupted();
    colour_map();
    start();
    unsigned level = total();
    printf("PASS boot held, 500 ms settle, 57%% 4060 K warm/cool %u/%u\n", pins.warm, pins.cool);
    run(0, 600000);
    assert(total() == level && pins.en);
    tap(WHEEL_LEFT);
    assert(target.brightness_pct == 52 && total() < level);
    run(0, 30);
    assert(ctl.report.light.level_pct == 52 && !ctl.report.light.fading);
    tap(WHEEL_RIGHT);
    run(0, 30);
    assert(target.brightness_pct == 57 && total() == level);
    run(WHEEL_MIDDLE, 1500);
    run(0, 90);
    unsigned k = target.cct_k;
    assert(k > 4060 && target.on);
    run(WHEEL_MIDDLE, 1500);
    run(0, 90);
    assert(target.cct_k < k && target.on);
    tap(WHEEL_MIDDLE);
    run(0, 400);
    assert(!target.on && !pins.en && !total() && !deadline);
    tap(WHEEL_RIGHT);
    run(0, 1100);
    assert(target.on && total() > level);
    tap(WHEEL_MIDDLE);
    tap(WHEEL_MIDDLE);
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
            assert(total() > last && total() <= 8192);
            last = total();
        }
        assert(last == 8192);
        if (color == 2700) assert(!pins.cool);
        if (color == 5000) assert(!pins.warm);
    }
    for (int k2 = 5000; k2 >= 2700; --k2) {
        target.cct_k = k2;
        run(0, 10);
        assert(total() > 0 && total() <= 8192);
        // One latch of headroom, never a growing deficit until release.
        if (k2 > 2700 && k2 <= 4998) assert(total() >= 8184);
    }
    for (int k2 = 2700; k2 <= 5000; k2 += 5) {
        target.cct_k = k2;
        run(0, 10);
        assert(total() > 0 && total() <= 8192);
        if (k2 >= 2710 && k2 < 5000) assert(total() >= 8158);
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
    tap(WHEEL_MIDDLE);
    pd.requested_mv = 20000;
    run(0, 3000);
    assert(!pins.en && !target.on);
    puts("PASS weak supply, source change, stale PD, late task, EN loss, guard, BOOT, no auto restart");
}

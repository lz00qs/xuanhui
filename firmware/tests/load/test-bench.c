#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "bench.h"

static bench_t b;
static power_report_t p;
static pd_status_t s;
static board_feedback_t pins;
static int64_t now, guard;
static bool bad_guard, fail_write, clamp, freeze, bad_read;
static wheel_t wheel;
static light_target_t intent;
static reset_button_t reset;

bool bench_guard_start(unsigned ms)
{
    assert(!guard && !pins.en && !pins.cool && !pins.warm);
    if (bad_guard) return false;
    guard = now + ms;
    return true;
}

bool bench_guard_stop(void)
{
    assert(guard && !pins.en && !pins.cool && !pins.warm);
    guard = 0;
    return true;
}

esp_err_t board_off(void) { pins = (board_feedback_t){0}; return ESP_OK; }
esp_err_t board_feedback(board_feedback_t *out) { *out = pins; return bad_read ? ESP_FAIL : ESP_OK; }
esp_err_t board_read_en(bool *out) { *out = pins.en; return ESP_OK; }
esp_err_t board_release_en(void)
{
    assert(guard && !pins.en && !pins.cool && !pins.warm);
    pins.en = !clamp;
    return ESP_OK;
}

esp_err_t board_set_pwm(uint32_t w, uint32_t c)
{
    assert(pins.en && guard && now - b.enabled_at >= 500);
    assert((!w || w >= 163) && (!c || c >= 163) && w + c <= 819);
    assert(w + pins.cool <= 819 && c + pins.warm <= 819);
    if (fail_write) return ESP_FAIL;
    pins.warm = w;
    pins.cool = c;
    return ESP_OK;
}

static void tick(bench_mode_t mode, bench_keys_t keys)
{
    now += 10;
    if (!freeze) s.sampled_ms = now;
    bench_command_t cmd = {mode, now, 20000};
    bool allowed = b.report.mode == BENCH_HINTS || b.report.state == BENCH_IDLE;
    reset_scan(&reset, (keys & BOARD_BOOT) != 0, allowed, b.report.reset_inhibited, now);
    p.reset = reset.report;
    if (mode == BENCH_LOCAL) {
        wheel_cancel(&wheel);
        light_change(&intent, LIGHT_POWER, 0);
    }
    if (mode == BENCH_LOCAL || b.report.mode == BENCH_LOCAL) {
        wheel_scan(&wheel, &intent, keys, now);
        p.wheel = wheel.report;
    }
    bench_step(&b, &p, &s, cmd, keys, now);
    assert(!guard || now < guard);
    if (pins.en) assert(guard);
    if (!pins.en) assert(!pins.cool && !pins.warm);
}

static void wait_ms(int duration, bench_keys_t keys)
{
    for (int i = 0; i < duration; i += 10) tick(BENCH_NONE, keys);
}

static void init(void)
{
    b = (bench_t){0};
    p = (power_report_t){0};
    pins = (board_feedback_t){0};
    now = guard = 0;
    wheel = (wheel_t){0};
    reset = (reset_button_t){0};
    intent = (light_target_t)XH_LIGHT_DEFAULT_TARGET;
    bad_guard = fail_write = clamp = freeze = bad_read = false;
    s = (pd_status_t){
        .state = PD_AMBIGUOUS, .requested_mv = 20000, .available_ma = 3000, .floor_mv = 5000,
        .raw = {.address = 0x22, .protocol = 0x88, .current_50ma = 60,
                .caps = {0xa1,0x67,0x2c,0x91,0x81,0x08,0x2c,0xd1,0x02,0x00,0x2c,0xb1,
                         0x04,0x00,0x2c,0x41,0x06,0x00,0x3c,0x32,0xdc,0xc0,0x3c,0x2d,
                         0xa4,0xc1,0x57,0xbc,0xf4,0x7e}},
    };
    assert(pd_decode(s.raw.caps, PD_CAP_BYTES, &s.caps));
}

static void ready(void)
{
    wait_ms(2000, KEYS_UP);
    assert(b.report.ready && b.report.state == BENCH_IDLE && !pins.en);
}

static void press(void)
{
    wait_ms(100, KEY_MIDDLE);
    assert(!pins.en);
    wait_ms(50, KEYS_UP);
}

static void arm(bench_mode_t mode)
{
    tick(mode, KEYS_UP);
    assert(b.report.state == BENCH_ARMED && !pins.en && !guard);
}

static void run(bench_mode_t mode, int ms, unsigned w, unsigned c)
{
    arm(mode);
    uint32_t starts = b.report.starts;
    press();
    assert(pins.en && !pins.warm && !pins.cool);
    assert(guard == now + ms + 250 + ((w || c) ? 500 : 0));
    if (w || c) {
        wait_ms(490, KEYS_UP);
        assert(!pins.cool && !pins.warm);
        wait_ms(10, KEYS_UP);
    }
    wait_ms(ms - 10, KEYS_UP);
    assert(pins.en && pins.warm == w && pins.cool == c);
    wait_ms(10, KEYS_UP);
    assert(!pins.en && !guard && b.report.state == BENCH_IDLE && !b.report.ready);
    assert(!strcmp(b.report.result, "completed") && b.report.saw_en);
    assert(b.report.seen_warm == w && b.report.seen_cool == c);
    assert(b.report.pwm_ms == ((w || c) ? ms : 0));
    assert(b.report.completed & (1U << mode));
    tick(mode, KEYS_UP);
    assert(b.report.state == BENCH_IDLE);
    press();
    wait_ms(5100, KEYS_UP);
    assert(b.report.ready && b.report.starts == starts + 1);
}

static void script(bench_mode_t mode)
{
    arm(mode);
    press();
    assert(pins.en && guard == now + 5250 && p.light.waiting);
    wait_ms(500, KEYS_UP);
    assert(!pins.warm && !pins.cool && !p.light.waiting);
    wait_ms(350, KEYS_UP);
    assert(pins.warm && (mode == BENCH_SWEEP ? !pins.cool : pins.cool > pins.warm));
    unsigned peak = pins.warm + pins.cool;
    wait_ms(950, KEYS_UP);
    if (mode == BENCH_REVERSE) assert(pins.warm + pins.cool < peak);
    wait_ms(500, KEYS_UP);
    assert(pins.warm && pins.cool && pins.cool > pins.warm);
    wait_ms(1200, KEYS_UP);
    if (mode == BENCH_SWEEP) assert(!pins.warm && pins.cool);
    else assert(pins.warm + pins.cool == peak);
    wait_ms(1400, KEYS_UP);
    assert(pins.en && !pins.cool && !pins.warm && b.report.zero_tail);
    wait_ms(100, KEYS_UP);
    assert(!pins.en && !guard && b.report.state == BENCH_IDLE);
    assert(b.report.both_seen && b.report.peak_total <= 819 && b.report.changes >= 40);
    assert((b.report.completed & (1U << mode)) && !p.light.target.on);
    printf("PASS %s: peak sum=%u changes=%u, saw both, zero before EN low\n",
           bench_mode_name(mode), b.report.peak_total, b.report.changes);
    wait_ms(5100, KEYS_UP);
}

static void local_controls(void)
{
    init(); ready();
    assert(!bench_allowed(&b.report, (bench_command_t){BENCH_LOCAL, now, 20000}));
    run(BENCH_BOOST, 5000, 0, 0);
    arm(BENCH_LOCAL); wait_ms(100, KEYS_UP);
    press(); wait_ms(1000, KEYS_UP);
    assert(pins.en && pins.warm == 205 && pins.cool == 494 && p.wheel.taps == 1);
    wait_ms(100, WHEEL_LEFT); wait_ms(100, KEYS_UP);
    assert(p.wheel.intent.brightness_pct == 45 && pins.warm + pins.cool < 699);
    wait_ms(100, WHEEL_RIGHT); wait_ms(100, KEYS_UP);
    assert(p.wheel.intent.brightness_pct == 50 && pins.warm + pins.cool == 699);
    wait_ms(100, WHEEL_MIDDLE); wait_ms(400, KEYS_UP);
    assert(!pins.en && !guard && b.report.zero_tail && p.wheel.taps == 2);
    assert(!strcmp(b.report.result, "local_off"));
    wait_ms(5200, KEYS_UP);
    arm(BENCH_LOCAL); wait_ms(100, KEYS_UP);
    wait_ms(1610, WHEEL_MIDDLE); wait_ms(40, KEYS_UP);
    assert(pins.en && p.wheel.intent.cct_k == 4500 && p.light.cct_k == 4500);
    unsigned w = pins.warm, c = pins.cool;
    wait_ms(500, KEYS_UP);
    assert(pins.warm == w && pins.cool == c && p.light.cct_k == 4500);
    wait_ms(1610, WHEEL_MIDDLE); wait_ms(40, KEYS_UP);
    assert(pins.en && p.wheel.intent.cct_k == 4000 && p.light.cct_k == 4000);
    wait_ms(2000, KEYS_UP);
    assert(!pins.en && !guard && b.report.zero_tail && b.report.en_ms == 5000);
    assert(!strcmp(b.report.result, "completed"));
    wait_ms(5200, KEYS_UP);
    arm(BENCH_LOCAL); wait_ms(100, KEYS_UP);
    wait_ms(1500, WHEEL_RIGHT);
    assert(pins.en && p.wheel.repeats && pins.warm + pins.cool <= 819);
    tick(BENCH_NONE, BOARD_BOOT);
    assert(!pins.en && !guard && !strcmp(b.report.result, "key_stop"));
    puts("PASS wheel local short on/off, +/-5, alternating holds, timeout, SW1 emergency stop");
}

static void hints_test(void)
{
    init(); ready();
    run(BENCH_BOOST, 5000, 0, 0);
    arm(BENCH_HINTS);
    wait_ms(120, WHEEL_MIDDLE); wait_ms(100, KEYS_UP);
    assert(!pins.en && b.report.state == BENCH_ARMED && b.report.reset_inhibited);
    wait_ms(9100, BOARD_BOOT);
    assert(pins.en && !pins.warm && !pins.cool);
    assert(p.reset.rehearsal && p.reset.single == 1 && p.reset.twice == 1);
    wait_ms(300, KEYS_UP);
    assert(p.reset.simulated == 1 && p.reset.result == RESET_SIMULATED);
    assert(!pins.en && !guard && b.report.zero_tail && b.report.changes == 6);
    assert(b.report.peak_total <= 819 && !strcmp(b.report.result, "completed"));
    wait_ms(5100, KEYS_UP);
    arm(BENCH_HINTS);
    wait_ms(10000, BOARD_BOOT);
    assert(!pins.en && !guard && b.report.state == BENCH_IDLE);
    wait_ms(300, KEYS_UP);
    assert(p.reset.simulated == 2 && p.reset.result == RESET_SIMULATED);
    wait_ms(5100, KEYS_UP);
    arm(BENCH_HINTS); wait_ms(1000, BOARD_BOOT); wait_ms(300, KEYS_UP);
    assert(!pins.en && !guard && b.report.state == BENCH_IDLE && p.reset.result == RESET_EARLY);
    wait_ms(9100, BOARD_BOOT); wait_ms(300, KEYS_UP);
    assert(!pins.en && p.reset.result == RESET_SIMULATED && b.report.reset_inhibited);
    init(); ready(); run(BENCH_BOOST, 5000, 0, 0); arm(BENCH_HINTS);
    tick(BENCH_NONE, BOARD_BOOT | WHEEL_MIDDLE);
    assert(b.report.state == BENCH_IDLE && !pins.en && b.report.reset_inhibited);
    assert(b.report.cancel_keys == (BOARD_BOOT | WHEEL_MIDDLE));
    wait_ms(9100, BOARD_BOOT); wait_ms(300, KEYS_UP);
    assert(!pins.en && p.reset.result == RESET_SIMULATED);
    init(); ready(); run(BENCH_BOOST, 5000, 0, 0); arm(BENCH_HINTS);
    tick(BENCH_STOP, KEYS_UP);
    wait_ms(9200, BOARD_BOOT); wait_ms(300, KEYS_UP);
    assert(!pins.en && b.report.reset_inhibited && p.reset.result == RESET_SIMULATED);
    puts("PASS inhibit stays latched after wheel conflict, early release and disconnected rehearsal");
    init(); ready(); arm(BENCH_BOOST);
    wait_ms(9100, BOARD_BOOT); wait_ms(300, KEYS_UP);
    assert(!pins.en && !p.reset.single && !p.reset.twice && p.reset.phase == RESET_READY);
    puts("PASS SW1 rehearsal: three pulses, early cancel, held past window and emergency-stop isolation");
}

static void lit(void)
{
    init();
    ready();
    run(BENCH_BOOST, 5000, 0, 0);
    arm(BENCH_COOL2);
    press();
    wait_ms(600, KEYS_UP);
    assert(pins.cool == 163);
}

int main(void)
{
    hints_test();
    local_controls();
    init();
    wait_ms(3000, KEY_MIDDLE);
    tick(BENCH_BOOST, KEY_MIDDLE);
    ready();
    assert(!b.report.starts && !b.report.completed);
    assert(!bench_allowed(&b.report, (bench_command_t){BENCH_BOOST, now, 18999}));
    assert(!bench_allowed(&b.report, (bench_command_t){BENCH_BOOST, now, 21001}));
    assert(!bench_allowed(&b.report, (bench_command_t){BENCH_MODE_COUNT, now, 20000}));
    assert(!bench_allowed(&b.report, (bench_command_t){BENCH_COOL2, now, 20000}));
    arm(BENCH_BOOST);
    wait_ms(20, KEY_MIDDLE);
    wait_ms(100, KEYS_UP);
    assert(!pins.en && b.report.state == BENCH_ARMED);
    wait_ms(1300, KEY_MIDDLE);
    ready();
    arm(BENCH_BOOST);
    tick(BENCH_NONE, KEY_OTHER);
    ready();
    arm(BENCH_BOOST);
    wait_ms(120010, KEYS_UP);
    press();
    ready();
    assert(!b.report.starts && !pins.en);
    puts("PASS boot hold, bounce, long press, non-center, arm expiry and manual voltage gates");
    run(BENCH_BOOST, 5000, 0, 0);
    run(BENCH_COOL2, 1000, 0, 163);
    assert(!bench_allowed(&b.report, (bench_command_t){BENCH_WARM10, now, 20000}));
    run(BENCH_WARM2, 1000, 163, 0);
    run(BENCH_WARM10, 5000, 819, 0);
    run(BENCH_COOL10, 5000, 0, 819);
    puts("PASS five one-shot presets, settle, deadline, history, cooldown and prerequisites");
    assert(!bench_allowed(&b.report, (bench_command_t){BENCH_SWEEP, now, 20000}));
    script(BENCH_MIX);
    script(BENCH_SWEEP);
    script(BENCH_REVERSE);
    arm(BENCH_MIX); press(); wait_ms(650, KEYS_UP);
    assert(pins.warm && pins.cool);
    s.state = PD_REQUESTING;
    tick(BENCH_NONE, KEYS_UP);
    assert(!pins.en && !guard && !b.report.completed && !p.light.target.on);
    puts("PASS mid-fade PD loss, no restart");
    // Enforce the count budget even for an overlarge synthetic demand.
    init();
    ready(); run(BENCH_BOOST, 5000, 0, 0); arm(BENCH_MIX); press(); wait_ms(500, KEYS_UP);
    assert(power_bench_output(&p, (power_request_t){.on=true, .warm=4096, .cool=4096}));
    assert(pins.warm == 409 && pins.cool == 409 && !p.limit.model.verified);
    assert(power_bench_output(&p, (power_request_t){.on=true, .warm=8192}));
    // Use all remaining space even if the old cold pulse is still latched.
    assert(pins.warm == BENCH_MAX_TOTAL - 409 && !pins.cool);
    assert(power_bench_output(&p, (power_request_t){.on=true, .warm=8192}));
    assert(pins.warm == 819 && !pins.cool);
    tick(BENCH_STOP, KEYS_UP);
    assert(!pins.en && !guard);
    init();
    s.state = PD_UNPROVEN;
    s.floor_mv = 0;
    ready();
    tick(BENCH_NONE, KEY_MIDDLE);
    tick(BENCH_BOOST, KEY_MIDDLE);
    ready();
    assert(b.report.mode == BENCH_NONE && !b.report.starts);
    bench_step(&b, &p, &s, (bench_command_t){BENCH_BOOST, now - 200, 20000}, KEYS_UP, now);
    assert(!strcmp(b.report.result, "rejected") && b.report.state == BENCH_IDLE);
    arm(BENCH_BOOST);
    tick(BENCH_STOP, KEYS_UP);
    press();
    ready();
    assert(!b.report.starts);
    arm(BENCH_BOOST);
    s.requested_mv = 5000;
    s.state = PD_INFERRED;
    s.inferred_mv = 5000;
    s.caps.count = s.caps.best = 1;
    press();
    wait_ms(3000, KEYS_UP);
    assert(!b.report.ready && !b.report.starts && b.report.state == BENCH_IDLE);
    puts("PASS held input, expired command, queued stop and Mac 5 V rejection");
    for (int i = 0; i < 12; i++) {
        lit();
        switch (i) {
            case 0: s.state = PD_REQUESTING; break;
            case 1: s.state = PD_IO_ERROR; break;
            case 2: s.available_ma = 3050; break;
            case 3: s.raw.caps[1] ^= 2; break;
            case 4: s.raw.protocol |= PD_EPR; break;
            case 5: pins.en = false; break;
            case 6: now += 90; break;
            case 7: freeze = true; wait_ms(290, KEYS_UP); break;
            case 8: pins.cool = 0; break;
            case 9: bad_read = true; break;
            case 10: s.requested_mv = 5000; break;
            case 11: s.caps.objects[0].ma = 5000; break;
        }
        tick(BENCH_NONE, KEYS_UP);
        assert(!pins.en && !guard && !b.report.completed);
        if (!i) {
            assert(!power_off_confirmed(&p, now));
            tick(BENCH_NONE, KEYS_UP);
            assert(power_off_confirmed(&p, now));
        }
        if (i == 8 || i == 9) assert(b.report.state == BENCH_FAULT);
        wait_ms(5000, KEYS_UP);
        assert(!pins.en && b.report.starts == 2);
    }
    puts("PASS 12 live aborts, negotiation interlock, no automatic retries");
    lit();
    tick(BENCH_STOP, KEYS_UP);
    assert(!pins.en && !guard && !strcmp(b.report.result, "cancelled"));
    for (int i = KEY_MIDDLE; i <= KEY_OTHER; ++i) {
        lit();
        tick(BENCH_NONE, i);
        assert(!pins.en && !guard && !strcmp(b.report.result, "key_stop"));
    }
    init(); ready(); arm(BENCH_BOOST); clamp = true; press(); tick(BENCH_NONE, KEYS_UP);
    assert(!pins.en && !guard && !strcmp(b.report.result, "en_lost"));
    init(); ready(); arm(BENCH_BOOST); bad_guard = true; press();
    assert(!pins.en && !guard && b.report.state == BENCH_FAULT);
    init(); ready(); run(BENCH_BOOST, 5000, 0, 0);
    arm(BENCH_WARM2); press(); fail_write = true; wait_ms(600, KEYS_UP);
    assert(!pins.en && !guard && b.report.state == BENCH_FAULT);
    puts("PASS local and remote stop, EN clamp, guard and PWM write faults");
}

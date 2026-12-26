#include <assert.h>
#include <stdlib.h>
#include <stdio.h>
#include "power.h"
#include "pd.h"
#include "settings.h"
#include "xuanhui-hub.h"

// Run the production 10 ms control loop against simulated GPIO and PD.
static int64_t now, enabled;
static unsigned keys, accepts, rejects, windows;
static unsigned mv = 12000, ma = 3000;
static board_feedback_t pins;
static xh_pair_state_t pair;
static unsigned clears;
static bool fault_case;
static lamp_input_t input;

xh_pair_state_t network_pair_state(void) { return pair; }
bool network_pair_granted(void) { return false; }
bool network_pair_clear_bonds(void)
{
    assert(pair == XH_PAIR_OPEN && xh_operation() == XH_NORMAL);
    ++clears;
    pair = XH_PAIR_IDLE;
    return true;
}
void network_pair_decide(bool accept)
{
    assert(pair == XH_PAIR_PENDING && xh_operation() == XH_NORMAL);
    if (accept) ++accepts;
    else ++rejects;
    pair = XH_PAIR_IDLE;
}

void network_button_release(int64_t pressed, unsigned held)
{
    assert(!pins.en && pressed >= SW1_BOOT_GUARD_MS);
    assert(held >= SW1_PAIR_MIN_MS && held <= SW1_PAIR_MAX_MS);
    assert(now == pressed + held + SW1_RELEASE_MS && pair == XH_PAIR_IDLE);
    ++windows;
    pair = XH_PAIR_OPEN;
}

int64_t esp_timer_get_time(void) { return now * 1000; }
void capture_log(const char *format, ...) { (void)format; }
unsigned board_keys(void) { return keys; }
esp_err_t board_feedback(board_feedback_t *out) {
    *out = pins;
    return fault_case && now == 4000 ? ESP_FAIL : ESP_OK;
}
esp_err_t board_read_en(bool *out) { *out = pins.en; return ESP_OK; }
esp_err_t board_off(void) { pins = (board_feedback_t){0}; return ESP_OK; }
esp_err_t board_release_en(void)
{
    assert(!pins.en && !pins.warm && !pins.cool && xh_operation() == XH_NORMAL);
    assert(mv >= 12000 && ma == 3000);
    enabled = now;
    pins.en = true;
    return ESP_OK;
}
esp_err_t board_set_pwm(uint32_t warm, uint32_t cool)
{
    assert(pins.en && now >= enabled + 500);
    assert(!warm || warm >= BENCH_MIN_COUNTS);
    assert(!cool || cool >= BENCH_MIN_COUNTS);
    if (!input.full_mw || pair != XH_PAIR_IDLE) {
        assert(warm + cool <= 603); // 10% on the actual lamp curve.
        assert(warm + cool <= 819 && warm + pins.cool <= 819 && cool + pins.warm <= 819);
        assert((uint64_t)(warm + cool) * 35000 <=
               (uint64_t)(mv * ma / 1000 * 9 / 10 - 1000) * POWER_PERIOD);
    }
    pins.warm = warm;
    pins.cool = cool;
    return ESP_OK;
}
esp_err_t board_set_pdm(pdm_plan_t p) { abort(); }
lamp_input_t settings_lamp_input(void) { return input; }
void settings_snapshot(settings_report_t *out) { *out = (settings_report_t){.stored = XH_PREF_DEFAULT}; }
void pd_snapshot(pd_report_t *out)
{
    *out = (pd_report_t){.status = {
        .state = mv ? PD_INFERRED : PD_NO_LINK, .sampled_ms = now, .requested_mv = mv,
        .available_ma = ma, .raw = {.address = 0x22, .protocol = PD_ACTIVE, .current_50ma = ma / 50},
        .caps = {.count = 1, .best = 1, .objects = {{.mv = mv, .ma = ma}}},
    }};
}

void vTaskDelay(unsigned ms)
{
    static unsigned rises, falls, last, changes;
    unsigned count = pins.warm + pins.cool;
    light_view_t v;
    assert(ms == POWER_TICK_MS && power_light_view(NULL, &v));
    assert(now < 115000 && v.target.brightness_pct == 50 && v.target.cct_k == 4000);
    if (fault_case) {
        assert(!count && !pins.en && !v.target.on);
        if (now >= 4000) assert(v.output.state == POWER_BOARD_FAULT);
        if (now == 5000 || now == 8200) keys = BOARD_BOOT;
        if (now == 6200 || now == 10200) keys = 0;
        assert(now < 10600);
        now += ms;
        return;
    }
    assert(v.output.wheel.intent.brightness_pct == 50 && v.output.wheel.intent.cct_k == 4000);
    assert(!v.output.wheel.taps && !v.output.wheel.left && !v.output.wheel.last_direction);
    if (!input.full_mw) assert(!v.target.on && !v.web_start_ready);
    if (pair != XH_PAIR_IDLE) assert(!v.web_start_ready && !power_identify());
#ifdef XH_DEV_BOARD
    // Even a synthetic valid high rail must not power a maintenance hint on CH340.
    assert(!pins.en && !count && !rises && !falls && !changes);
#endif
    if (count && !last) ++rises;
    if (!count && last) ++falls;
    if (count != last) ++changes;
    last = count;
    switch (now) {
    case 2900: keys = BOARD_BOOT; break;
    case 6100: keys = 0; break; // Started before the 3 s boot guard.
    case 6800: assert(!windows); keys = BOARD_BOOT; break;
    case 9800: keys = 0; break;
    case 10010: assert(windows == 1 && pair == XH_PAIR_OPEN); break;
    case 13000: {
        light_patch_t patch = {.set_on = true, .on = true, .brightness = 33};
        assert(!power_light_view(&patch, &v) && !light_set_brightness(45));
        break;
    }
    case 14900:
#ifndef XH_DEV_BOARD
        assert(pins.en && count && rises == 1 && changes > 100);
#endif
        assert(v.version == 1);
        keys = WHEEL_MIDDLE;
        break;
    case 15000:
        rises = falls = 0;
        pair = XH_PAIR_PENDING;
        break;
    case 17000:
#ifndef XH_DEV_BOARD
        assert(pins.en && count == 603 && rises == 4 && falls == 4); // 3 flashes then steady.
#endif
        assert(!accepts && !rejects);
        keys = 0;
        break;
    case 17100: keys = WHEEL_LEFT | WHEEL_MIDDLE; break;
    case 17200: keys = WHEEL_MIDDLE; break;
    case 17300: assert(!accepts && !rejects); keys = 0; break;
    case 17400: keys = WHEEL_MIDDLE; break;
    case 17430: assert(!accepts); break;
    case 17440: assert(accepts == 1 && pair == XH_PAIR_IDLE && !pins.en); break;
    case 18300: assert(!pins.en && v.version == 1); keys = 0; break;
    case 18400: pair = XH_PAIR_PENDING; mv = 0; break;
    case 20600: assert(!pins.en); keys = WHEEL_LEFT; break;
    case 20700: assert(rejects == 1 && pair == XH_PAIR_IDLE); break;
    case 20900: keys = 0; break;
    case 21100: pair = XH_PAIR_OPEN; mv = 9000; break;
    case 23400: assert(!pins.en); mv = 12000; ma = 400; break; // 4.32 W after headroom.
    case 26000: assert(!pins.en); ma = 3000; break;
    case 29000:
#ifndef XH_DEV_BOARD
        assert(pins.en && count);
#endif
        assert(xh_claim(XH_UPDATING));
        break;
    case 29010: assert(!pins.en); pair = XH_PAIR_IDLE; xh_ota_failed(); break;
    case 29500: pair = XH_PAIR_OPEN; break;
    case 32200: pair = XH_PAIR_IDLE; break; // Network deadline expired.
    case 32210: assert(!pins.en && !v.web_start_ready && v.version == 1); break;
    case 32500:
        puts("PASS pair breathing, 3 flashes, guarded SW2 accept/reject, no PD, budget, OTA, timeout and preferences");
#ifndef XH_DEV_BOARD
        input = (lamp_input_t){.full_mw = 36000, .idle_mw = 1000};
#endif
        break;
#ifndef XH_DEV_BOARD
    case 34200: {
        light_patch_t patch = {.set_on = true, .on = true};
        assert(v.web_start_ready && power_light_view(&patch,&v));
        break;
    }
    case 35300: assert(pins.en && count); keys = BOARD_BOOT; break;
    case 35310: assert(!pins.en && !v.target.on); break;
    case 40300: keys = 0; break;
    case 40510: assert(pair == XH_PAIR_OPEN && windows == 2); break;
    case 41600:
        assert(count && count <= 819 && !v.target.on);
        pins.en = false;
        break;
    case 41610: assert(!pins.en && !count); break;
    case 44600:
        assert(!pins.en);
        pair = XH_PAIR_IDLE;
        input = (lamp_input_t){0};
        puts("PASS emergency stop, held 5 s to pair, EN loss and no automatic restart");
        break;
#endif
    case 45000: keys = WHEEL_RIGHT; pair = XH_PAIR_OPEN; break;
    case 52000: keys = 0; break; // Already held on window entry.
    case 52300: keys = WHEEL_RIGHT; break;
    case 55100: keys = 0; break;
    case 55500: assert(!clears); keys = WHEEL_RIGHT; break;
    case 61600: keys = 0; break;
    case 72000: keys = WHEEL_RIGHT; break; // Second hold too late.
    case 75000: keys = 0; break;
    case 75300: assert(!clears); keys = WHEEL_RIGHT; break;
    case 81500: keys = 0; break;
    case 82100: keys = WHEEL_RIGHT; break;
    case 84100: assert(!clears); break;
    case 84120: assert(clears == 1 && pair == XH_PAIR_IDLE); break;
    case 84500: keys = 0; break;
    case 85000:
        assert(!count && !pins.en && clears == 1);
        puts("PASS bond recovery needs two fresh right holds, bounded gap and stable release");
        keys = BOARD_BOOT; rises = falls = 0; break;
    case 95100: keys = 0; break;
    case 96700: assert(xh_operation() == XH_NORMAL); break;
    case 96710:
        assert(!count && !pins.en && xh_operation() == XH_RESETTING);
#ifndef XH_DEV_BOARD
        assert(rises == 5 && falls == 5);
#endif
        puts("PASS reset waits for five flashes and release; dev board remains dark");
        exit(0);
    }
    now += ms;
}

void test_reboot(void)
{
    assert(fault_case && now == 10410 && xh_operation() == XH_UPDATING && !pins.en);
    puts("PASS latched fault stays dark, explicit 2 s SW1 recovery without erase");
    exit(0);
}

int main(int argc, char **argv)
{
    fault_case = argc > 1;
    power_start();
    return 1;
}

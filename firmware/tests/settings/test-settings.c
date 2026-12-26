#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "settings-store.h"
#include "nvs.h"
#include "wheel.h"

typedef struct {
    bool network, lighting, ble, calibration, other;
    uint64_t value;
    uint8_t marker;
    uint64_t lamp_input;
    bool maintenance, access;
    bool spaces[5];
    bool device_name;
} flash_t;

static flash_t flash, durable;
static bool wrong_type, eager, fail_open;
static unsigned step, cut;

static bool fail(void) { return ++step == cut; }
static void changed(void) { if (eager) durable = flash; }

esp_err_t nvs_open(const char *space, int mode, nvs_handle_t *handle)
{
    const char *names[] = {"xh_hap_ctrl","xh_hap_main","xh_homekit","nimble_bond","xh_ble_peers"};
    for (int i = 0; i < 5; i++) {
        if (strcmp(space,names[i])) continue;
        if (mode == NVS_READONLY && !flash.spaces[i]) return ESP_ERR_NVS_NOT_FOUND;
        *handle = i;
        return ESP_OK;
    }
    assert(!strcmp(space, "xuanhui") && mode == NVS_READWRITE);
    if (fail_open) return ESP_FAIL;
    *handle = 7;
    return ESP_OK;
}
void nvs_close(nvs_handle_t h) { assert(h >= 0 && h < 5); }

esp_err_t nvs_erase_all(nvs_handle_t h)
{
    assert(durable.marker && h >= 0 && h < 5);
    if (fail()) return ESP_FAIL;
    flash.spaces[h] = false;
    changed();
    return ESP_OK;
}

esp_err_t nvs_get_u8(nvs_handle_t h, const char *key, uint8_t *v)
{
    assert(h == 7 && !strcmp(key,"xh_reset"));
    *v = flash.marker;
    return *v ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
}
esp_err_t nvs_set_u8(nvs_handle_t h, const char *key, uint8_t v)
{
    assert(h == 7 && !strcmp(key,"xh_reset") && v == 1);
    if (fail()) return ESP_FAIL;
    flash.marker = v;
    changed();
    return ESP_OK;
}
esp_err_t nvs_get_u64(nvs_handle_t h, const char *key, uint64_t *v)
{
    if (!strcmp(key, "xh_lamp_input")) {
        *v = flash.lamp_input;
        return *v ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
    }
    assert(h == 7 && !strcmp(key,"xh_lighting"));
    if (wrong_type) return ESP_ERR_NVS_TYPE_MISMATCH;
    *v = flash.value;
    return flash.lighting ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
}
esp_err_t nvs_set_u64(nvs_handle_t h, const char *key, uint64_t v)
{
    if (!strcmp(key, "xh_lamp_input")) {
        if (fail()) return ESP_FAIL;
        flash.lamp_input = v;
        changed();
        return ESP_OK;
    }
    assert(h == 7 && !strcmp(key,"xh_lighting"));
    if (wrong_type) return ESP_ERR_NVS_TYPE_MISMATCH;
    if (fail()) return ESP_FAIL;
    flash.value = v;
    flash.lighting = true;
    changed();
    return ESP_OK;
}
esp_err_t nvs_erase_key(nvs_handle_t h, const char *key)
{
    assert(h == 7);
    if (fail()) return ESP_FAIL;
    bool existed = false;
    if (!strcmp(key,"xh_reset")) {
        assert(!durable.network && !durable.lighting && !durable.ble && !durable.lamp_input &&
               !durable.maintenance && !durable.access && !durable.device_name);
        for (int i = 0; i < 5; ++i) assert(!durable.spaces[i]);
        existed = flash.marker;
        flash.marker = 0;
    } else if (!strcmp(key,"xh_network")) {
        assert(durable.marker);
        existed = flash.network;
        flash.network = false;
    } else if (!strcmp(key,"xh_lighting")) {
        existed = flash.lighting || wrong_type;
        wrong_type = flash.lighting = false;
    } else if (!strcmp(key,"xh_ble_bonds")) {
        assert(durable.marker);
        existed = flash.ble;
        flash.ble = false;
    } else if (!strcmp(key,"xh_lamp_input")) {
        assert(durable.marker);
        existed = flash.lamp_input != 0;
        flash.lamp_input = 0;
    } else if (!strcmp(key,"xh_access")) {
        assert(durable.marker);
        existed = flash.access;
        flash.access = false;
    } else if (!strcmp(key,"xh_maintenance")) {
        assert(durable.marker);
        existed = flash.maintenance;
        flash.maintenance = false;
    } else if (!strcmp(key,"xh_device_name")) {
        assert(durable.marker);
        existed = flash.device_name;
        flash.device_name = false;
    } else assert(0);
    changed();
    return existed ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
}
esp_err_t nvs_commit(nvs_handle_t h)
{
    assert(h == 7 || (h >= 0 && h < 5));
    if (fail()) return ESP_FAIL;
    durable = flash;
    return ESP_OK;
}

esp_err_t nvs_set_blob(nvs_handle_t h, const char *key, const void *v, size_t n)
{
    assert(h == 7 && !strcmp(key,"xh_network") && v && n);
    flash.network = true;
    changed();
    return ESP_OK;
}

static const preference_t def = XH_PREF_DEFAULT;
static const preference_t chosen = {73, 4111, 1};

static void damaged_marker(void)
{
    preference_t p;
    pref_source_t src;
    flash = durable = (flash_t){.marker = 2, .network = true, .access = true,
                                .calibration = true, .other = true};
    fail_open = true;
    assert(settings_erase() == ESP_FAIL && !step);
    fail_open = false;
    for (int i = 0; i < 3; ++i)
        assert(settings_open(&p, &src) == ESP_ERR_INVALID_STATE);
    assert(!step && durable.marker == 2 && durable.access && durable.network);
    // A failed marker commit must not start the destructive phase.
    cut = 2;
    assert(settings_erase() != ESP_OK && step == 2);
    flash = durable;
    assert(settings_open(&p, &src) == ESP_ERR_INVALID_STATE && flash.marker == 2);
    assert(flash.network && flash.access && flash.calibration && flash.other);
    cut = 0;
    assert(settings_erase() == ESP_OK);
    assert(!durable.marker && !durable.network && !durable.access);
    assert(durable.calibration && durable.other);
    assert(settings_open(&p, &src) == ESP_OK && src == PREF_MISSING);
    puts("PASS invalid reset marker, namespace open failure, interrupted repair and allowlisted reset");
}

static void expect_lamp(uint32_t full, uint32_t idle, unsigned lo, unsigned hi)
{
    lamp_input_t v = settings_read_lamp_input();
    assert(v.full_mw == full && v.idle_mw == idle && v.min_pct == lo && v.max_pct == hi);
}

static void lamp_settings(void)
{
    expect_lamp(0, 0, 1, 100);
    assert(settings_write_lamp_input((lamp_input_t){.full_mw = 48000, .idle_mw = 48000}) != ESP_OK);
    assert(settings_write_lamp_input((lamp_input_t){.full_mw = 48000, .idle_mw = 2000}) == ESP_OK);
    const uint64_t legacy = (UINT64_C(48000) << 32) | 2000;
    assert(durable.lamp_input == legacy);
    flash = durable;
    expect_lamp(48000, 2000, 1, 100);

    // All valid ranges, including adjacent endpoints. The power calculation
    // must stay independent of the user limits.
    lamp_input_t input = {.full_mw = 1000000, .idle_mw = 999999};
    for (input.min_pct = 1; input.min_pct < 100; ++input.min_pct) {
        for (input.max_pct = input.min_pct + 1; input.max_pct <= 100; ++input.max_pct) {
            assert(settings_write_lamp_input(input) == ESP_OK);
            flash = durable;
            expect_lamp(1000000, 999999, input.min_pct, input.max_pct);
        }
    }
    input = (lamp_input_t){.full_mw = 48000, .idle_mw = 2000, .min_pct = 20, .max_pct = 80};
    assert(lamp_pwm_cap(input, 25000) == POWER_PERIOD / 2);
    assert(settings_write_lamp_input(input) == ESP_OK);
    const uint64_t custom = durable.lamp_input;
    assert((custom >> 32) > LAMP_INPUT_MAX_MW); // Older firmware must not use this as watts.
    for (int bit = 0; bit < 64; ++bit) {
        flash.lamp_input = custom ^ (UINT64_C(1) << bit);
        expect_lamp(0, 0, 1, 100);
    }
    flash = durable;
    const uint8_t invalid[][2] = {{0, 80}, {1, 0}, {42, 42}, {90, 10}, {1, 101}};
    for (size_t i = 0; i < sizeof(invalid)/sizeof(invalid[0]); ++i) {
        input.min_pct = invalid[i][0];
        input.max_pct = invalid[i][1];
        assert(settings_write_lamp_input(input) == ESP_ERR_INVALID_ARG);
        assert(!lamp_pwm_cap(input, 60000));
    }
    expect_lamp(48000, 2000, 20, 80);

    // Interrupt the write or the commit. A reboot can only observe a
    // complete old configuration or a complete new one.
    const flash_t before = durable;
    const lamp_input_t next = {.full_mw = 36000, .idle_mw = 1000, .min_pct = 10, .max_pct = 90};
    for (int immediate = 0; immediate <= 1; ++immediate) {
        eager = immediate;
        for (cut = 1; cut <= 2; ++cut) {
            step = 0;
            flash = durable = before;
            assert(settings_write_lamp_input(next) != ESP_OK);
            flash = durable;
            if (immediate && cut == 2) expect_lamp(36000, 1000, 10, 90);
            else expect_lamp(48000, 2000, 20, 80);
        }
    }
    cut = 0;
    eager = false;
    input.min_pct = 1;
    input.max_pct = 100;
    assert(settings_write_lamp_input(input) == ESP_OK && durable.lamp_input == legacy);
    puts("PASS legacy lamp settings, 4950 brightness ranges, 64 corruptions, invalid endpoints and 4 write cuts");
}

static void preferences(void)
{
    preference_t out;
    pref_source_t source;
    flash.network = true;
    assert(settings_open(&out, &source) == ESP_OK && source == PREF_MISSING);
    assert(out.pct == 50 && out.k == 4000 && !out.direction && flash.network);
    lamp_settings();
    for (int dir = -1; dir <= 1; ++dir) {
        for (int pct = 1; pct <= 100; ++pct) {
            preference_t p = {pct, pct & 1 ? 2700 : 5000, dir};
            uint64_t raw = pref_encode(p);
            assert(pref_decode(raw,&out) && pref_encode(out) == raw);
            for (int i = 0; i < 64; ++i) {
                assert(!pref_decode(raw ^ (UINT64_C(1) << i), &out));
                assert(pref_encode(out) == pref_encode(def));
            }
        }
    }
    assert(!pref_encode((preference_t){101, 5000, 0}));
    assert(!pref_encode((preference_t){1, 2600, 0}));
    assert(!pref_encode((preference_t){10, 4400, 2}));
    assert(!pref_decode(0, &out));
    flash.lighting = true;
    flash.value = 123;
    assert(settings_open(&out,&source) == ESP_OK && source == PREF_INVALID && flash.network);
    wrong_type = true;
    assert(settings_open(&out,&source) == ESP_OK && source == PREF_INVALID && flash.network);
    assert(settings_write(chosen) == ESP_OK);
    flash = durable;
    assert(settings_open(&out,&source) == ESP_OK && source == PREF_VALID && flash.network);
    assert(pref_encode(out) == pref_encode(chosen));
    wheel_t s = {0};
    light_target_t t = {.brightness_pct = out.pct, .cct_k = out.k};
    s.report.last_direction = out.direction;
    assert(!t.on);
    for (int i = 0; i < 1800; i += 10) wheel_scan(&s,&t,i >= 100 && i < 1710 ? WHEEL_MIDDLE : 0,i);
    assert(t.on && t.cct_k == 3611 && t.brightness_pct == 73 && s.report.last_direction == -1);
    puts("PASS network-only migration, 19200 corruptions, type repair, cold boot and next direction");
    pref_tracker_t tracker = {.candidate = def, .stored = def};
    assert(!pref_due(&tracker, def, false, 10000));
    assert(!pref_due(&tracker, chosen, true, 11000));
    assert(!pref_due(&tracker, chosen, true, 31000));
    assert(!pref_due(&tracker, chosen, false, 32999));
    assert(pref_due(&tracker, chosen, false, 33000));
    assert(!pref_due(&tracker, def, false, 33001) && !tracker.pending);
    assert(!pref_due(&tracker, chosen, false, 33002));
    assert(!pref_due(&tracker, chosen, false, 34000));
    assert(pref_due(&tracker, chosen, false, 35002));
    tracker.stored = chosen;
    assert(!pref_due(&tracker, chosen, false, 92000));
    puts("PASS coalescing and no unchanged writes during holds, limits or power toggles");
}

static reset_button_t button;
static void ready(void)
{
    button = (reset_button_t){0};
    assert(!reset_scan(&button,true,true,false,0));
    assert(!reset_scan(&button,true,true,false,16000));
    assert(!reset_scan(&button,false,true,false,17000));
    assert(!reset_scan(&button,false,true,false,17200));
    assert(button.report.phase == RESET_READY);
    reset_scan(&button,true,true,false,18000);
    reset_scan(&button,true,true,false,18030);
    assert(button.report.phase == RESET_HELD);
}

static void buttons(void)
{
    unsigned ms[] = {100,2999,3000,5000,5001,8000,9999,10000,10010,11530,11700,12999,13000,18000};
    for (unsigned j=0; j < sizeof(ms)/sizeof(ms[0]); ++j) {
        ready();
        unsigned held = ms[j];
        for (unsigned t = 40; t < held; t += 10)
            assert(reset_scan(&button,true,true,false,18000+t) != RESET_EXECUTE);
        int64_t up = 18000 + held;
        assert(reset_scan(&button,false,true,false,up) != RESET_EXECUTE);
        assert(reset_scan(&button,false,true,false,up+199) != RESET_EXECUTE);
        int64_t due = up + SW1_RELEASE_MS;
        if (held >= SW1_CONFIRM_MS && due < 18000 + SW1_HINT_END_MS) {
            assert(button.report.result == RESET_FIVE);
            due = 18000 + SW1_HINT_END_MS;
            assert(!reset_scan(&button,false,true,false,due-1));
        }
        reset_event_t e = reset_scan(&button,false,true,false,due);
        assert(e == (held >= 10000 ? RESET_EXECUTE : RESET_EARLY));
        assert(button.report.held_ms == held);
        assert(!reset_scan(&button,false,true,false,up+8000));
    }
    ready();
    reset_scan(&button,false,true,false,25900);
    reset_scan(&button,true,true,false,25910);
    reset_scan(&button,false,true,false,25920);
    assert(reset_scan(&button,false,true,false,26120) == RESET_EARLY);
    ready();
    reset_scan(&button,false,true,false,30999);
    reset_scan(&button,true,true,false,31010);
    reset_scan(&button,false,true,false,31020);
    assert(!reset_scan(&button,false,true,false,31219));
    assert(reset_scan(&button,false,true,false,31220) == RESET_EXECUTE);
    ready();
    reset_scan(&button,false,true,false,27000);
    reset_scan(&button,true,true,false,27010);
    assert(reset_scan(&button,true,true,false,27040) == RESET_BOUNCE);
    assert(!reset_scan(&button,false,true,false,27100));
    ready();
    assert(reset_scan(&button,true,false,false,25000) == RESET_BLOCKED);
    assert(!reset_scan(&button,true,true,false,26500));
    assert(!reset_scan(&button,false,true,false,27000));
    assert(!reset_scan(&button,false,true,false,27200));
    assert(button.report.phase == RESET_READY);
    unsigned count = 0;
    for (int i=1; i<14000; ++i) count += reset_flash(i) && !reset_flash(i-1);
    assert(count == 5 && reset_flash(10000) && !reset_flash(11700));

    // The down edge, not the debounce timestamp, must be outside the boot guard.
    for (int start = 2999; start <= 3000; ++start) {
        button = (reset_button_t){0};
        reset_scan(&button,false,true,false,0);
        reset_scan(&button,false,true,false,200);
        reset_scan(&button,true,true,false,start);
        reset_scan(&button,true,true,false,start+30);
        reset_scan(&button,true,true,false,start+10000);
        reset_scan(&button,false,true,false,start+15000);
        assert((reset_scan(&button,false,true,false,start+15200) == RESET_EXECUTE) == (start == 3000));
    }
    ready();
    button.pair_only = true;
    assert(reset_scan(&button,true,true,false,24000) == RESET_BLOCKED);
    assert(!reset_scan(&button,false,true,false,31000));
    assert(!reset_scan(&button,false,true,false,31200));
    puts("PASS BOOT 3 s guard, 10 s reset, five pulses, stuck key, stable release and OTA cancel");
}

static void recovery(void)
{
    lamp_input_t range = {.full_mw = 48000, .idle_mw = 2000, .min_pct = 7, .max_pct = 75};
    assert(settings_write_lamp_input(range) == ESP_OK);
    const uint64_t custom = durable.lamp_input;
    for (int immediate = 0; immediate <= 1; ++immediate) {
        eager = immediate;
        for (unsigned f = 1; f <= 23; ++f) {
            flash = durable = (flash_t){true,true,true,true,true,pref_encode(chosen),0,custom,
                                        true,true,{true,true,true,true,true},true};
            cut = f;
            step = 0;
            assert((settings_erase() == ESP_OK) == (f == 23));
            flash = durable;
            bool started = flash.marker || !flash.network;
            cut = 0;
            preference_t p;
            pref_source_t src;
            assert(settings_open(&p,&src) == ESP_OK);
            if (started) {
                assert(!flash.network && !flash.lighting && !flash.ble && !flash.marker &&
                       !flash.lamp_input && !flash.maintenance && !flash.access && !flash.device_name);
                for (int i = 0; i < 5; ++i) assert(!flash.spaces[i]);
                assert(src == PREF_MISSING && pref_encode(p) == pref_encode(def));
                expect_lamp(0, 0, 1, 100);
            } else {
                assert(flash.network && flash.lighting && flash.ble && flash.device_name);
                assert(flash.spaces[4]);
                expect_lamp(48000, 2000, 7, 75);
            }
            assert(flash.calibration && flash.other);
            assert(settings_erase() == ESP_OK && settings_erase() == ESP_OK);
            assert(!flash.marker && !flash.network && !flash.lighting && !flash.ble);
            // Simulate a fresh setup followed by a second ordinary boot.
            assert(xh_claim(XH_SWITCHING));
            assert(settings_network_commit(7, "new", 3) == ESP_OK);
            xh_finish_switch();
            flash = durable;
            assert(settings_open(&p,&src) == ESP_OK && flash.network && !flash.marker);
            expect_lamp(0, 0, 1, 100);
            assert(src == PREF_MISSING && p.pct == 50 && p.k == 4000 && p.direction == 0);
            light_target_t target = {.brightness_pct = p.pct, .cct_k = p.k};
            wheel_t wheel = {.report.last_direction = p.direction};
            for (int t = 0; t < 100; t += 10) wheel_scan(&wheel, &target, 0, t);
            assert(!target.on);
            // First long press after a real erase must not inherit the old +1.
            for (int t = 100; t < 1800; t += 10)
                wheel_scan(&wheel, &target, t < 1710 ? WHEEL_MIDDLE : 0, t);
            assert(target.on && target.brightness_pct == 50 && target.cct_k == 4500);
            assert(wheel.report.last_direction == 1 && wheel.report.holds == 1);
            assert(!flash.lighting && flash.network && !flash.marker);
        }
    }
    puts("PASS 46 NVS cut points, name, BLE bonds and labels, HomeKit, maintenance and lamp-input erase, setup and reboot");
    assert(xh_claim(XH_SWITCHING) && !xh_claim(XH_UPDATING) && !xh_claim(XH_RESETTING));
    assert(settings_write_lamp_input(range) == ESP_ERR_INVALID_STATE);
    xh_ota_failed();
    assert(xh_operation() == XH_SWITCHING);
    xh_finish_switch();
    assert(settings_network_commit(7, "late", 4) != ESP_OK);
    assert(settings_write_ota(chosen) == ESP_ERR_INVALID_STATE);
    assert(xh_claim(XH_UPDATING) && !xh_claim(XH_RESETTING));
    assert(settings_write_lamp_input(range) == ESP_ERR_INVALID_STATE);
    assert(!xh_claim(XH_SWITCHING));
    xh_finish_switch();
    assert(xh_operation() == XH_UPDATING);
    assert(settings_write(chosen) != ESP_OK && xh_ota_generation() == 1);
    assert(settings_write_ota(chosen) == ESP_OK && durable.lighting && durable.value == pref_encode(chosen));
    assert(settings_network_commit(7, "late", 4) != ESP_OK);
    xh_ota_failed();
    assert(xh_claim(XH_RESETTING) && !xh_claim(XH_UPDATING));
    assert(settings_write_lamp_input(range) == ESP_ERR_INVALID_STATE);
    assert(!xh_claim(XH_SWITCHING));
    assert(!xh_claim(XH_RESETTING) && settings_write(chosen) != ESP_OK);
    assert(settings_erase() == ESP_OK);
    assert(settings_network_commit(7, "late", 4) != ESP_OK && !durable.network);
    xh_ota_failed();
    assert(xh_operation() == XH_RESETTING);
    puts("PASS mutually exclusive switch/OTA/reset, OTA preference flush and stale network writes blocked");
}

int main(void)
{
    damaged_marker();
    preferences();
    buttons();
    recovery();
}

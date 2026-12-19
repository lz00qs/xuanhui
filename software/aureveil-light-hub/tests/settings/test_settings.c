#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "settings_store.h"
#include "nvs.h"
#include "sw2.h"

typedef struct {
    bool network, lighting, ble, calibration, other;
    uint64_t value;
    uint8_t marker;
    uint64_t lamp_input;
    bool maintenance;
} flash_t;

static flash_t flash, durable;
static bool wrong_type, eager;
static unsigned step, cut;

static bool fail(void) { return ++step == cut; }
static void changed(void) { if (eager) durable = flash; }

esp_err_t nvs_open(const char *space, int mode, nvs_handle_t *handle)
{
    assert(!strcmp(space, "hub") && mode == NVS_READWRITE);
    *handle = 7;
    return ESP_OK;
}
esp_err_t nvs_get_u8(nvs_handle_t h, const char *key, uint8_t *v)
{
    assert(h == 7 && !strcmp(key,"reset_pending"));
    *v = flash.marker;
    return *v ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
}
esp_err_t nvs_set_u8(nvs_handle_t h, const char *key, uint8_t v)
{
    assert(h == 7 && !strcmp(key,"reset_pending") && v == 1);
    if (fail()) return ESP_FAIL;
    flash.marker = v;
    changed();
    return ESP_OK;
}
esp_err_t nvs_get_u64(nvs_handle_t h, const char *key, uint64_t *v)
{
    if (!strcmp(key, "lamp_input")) {
        *v = flash.lamp_input;
        return *v ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
    }
    assert(h == 7 && !strcmp(key,"lighting"));
    if (wrong_type) return ESP_ERR_NVS_TYPE_MISMATCH;
    *v = flash.value;
    return flash.lighting ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
}
esp_err_t nvs_set_u64(nvs_handle_t h, const char *key, uint64_t v)
{
    if (!strcmp(key, "lamp_input")) {
        if (fail()) return ESP_FAIL;
        flash.lamp_input = v;
        changed();
        return ESP_OK;
    }
    assert(h == 7 && !strcmp(key,"lighting"));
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
    if (!strcmp(key,"reset_pending")) {
        assert(!durable.network && !durable.lighting && !durable.ble && !durable.lamp_input && !durable.maintenance);
        existed = flash.marker;
        flash.marker = 0;
    } else if (!strcmp(key,"network")) {
        assert(durable.marker);
        existed = flash.network;
        flash.network = false;
    } else if (!strcmp(key,"lighting")) {
        existed = flash.lighting || wrong_type;
        wrong_type = flash.lighting = false;
    } else if (!strcmp(key,"ble_bonds")) {
        assert(durable.marker);
        existed = flash.ble;
        flash.ble = false;
    } else if (!strcmp(key,"lamp_input")) {
        assert(durable.marker);
        existed = flash.lamp_input != 0;
        flash.lamp_input = 0;
    } else if (!strcmp(key,"maintenance")) {
        assert(durable.marker);
        existed = flash.maintenance;
        flash.maintenance = false;
    } else assert(0);
    changed();
    return existed ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
}
esp_err_t nvs_commit(nvs_handle_t h)
{
    assert(h == 7);
    if (fail()) return ESP_FAIL;
    durable = flash;
    return ESP_OK;
}

esp_err_t nvs_set_blob(nvs_handle_t h, const char *key, const void *v, size_t n)
{
    assert(h == 7 && !strcmp(key,"network") && v && n);
    flash.network = true;
    changed();
    return ESP_OK;
}

static const preference_t def = PREF_DEFAULT;
static const preference_t chosen = {73, 4111, 1};

static void preferences(void)
{
    preference_t out;
    pref_source_t source;
    flash.network = true;
    assert(settings_open(&out, &source) == ESP_OK && source == PREF_MISSING);
    assert(out.pct == 50 && out.k == 4000 && !out.direction && flash.network);
    assert(!settings_read_lamp_input().full_mw);
    assert(settings_write_lamp_input((lamp_input_t){.full_mw = 48000, .idle_mw = 48000}) != ESP_OK);
    assert(settings_write_lamp_input((lamp_input_t){.full_mw = 48000, .idle_mw = 2000}) == ESP_OK);
    flash = durable;
    lamp_input_t input = settings_read_lamp_input();
    assert(input.full_mw == 48000 && input.idle_mw == 2000);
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
    sw2_t s = {0};
    light_target_t t = {.brightness_pct = out.pct, .cct_k = out.k};
    s.report.last_direction = out.direction;
    assert(!t.on);
    for (int i = 0; i < 1800; i += 10) sw2_scan(&s,&t,i >= 100 && i < 1710 ? SW2_MIDDLE : 0,i);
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
    unsigned ms[] = {100,4999,5000,7900,7999,8000,8010,12999,13000,18000};
    for (unsigned j=0; j < sizeof(ms)/sizeof(ms[0]); ++j) {
        ready();
        unsigned held = ms[j];
        for (unsigned t = 40; t < held; t += 10)
            assert(reset_scan(&button,true,true,false,18000+t) != RESET_EXECUTE);
        int64_t up = 18000 + held;
        assert(reset_scan(&button,false,true,false,up) != RESET_EXECUTE);
        assert(reset_scan(&button,false,true,false,up+199) != RESET_EXECUTE);
        reset_event_t e = reset_scan(&button,false,true,false,up+200);
        assert((e == RESET_EXECUTE) == (held >= 8000 && held < 13000));
        assert(button.report.single == (held >= 5000) && button.report.twice == (held >= 8000));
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
    assert(count == 3);
    puts("PASS BOOT startup, short/7.9/8/12.999/13 s, stuck, release bounce, 200 ms and OTA cancel");
}

static void recovery(void)
{
    for (int immediate = 0; immediate <= 1; ++immediate) {
        eager = immediate;
        for (unsigned f = 1; f <= 11; ++f) {
            flash = durable = (flash_t){true,true,true,true,true,pref_encode(chosen),0,
                                        (UINT64_C(48000) << 32) | 2000,true};
            cut = f;
            step = 0;
            assert((settings_erase() == ESP_OK) == (f == 11));
            flash = durable;
            bool started = flash.marker || !flash.network;
            cut = 0;
            preference_t p;
            pref_source_t src;
            assert(settings_open(&p,&src) == ESP_OK);
            if (started) {
                assert(!flash.network && !flash.lighting && !flash.ble && !flash.marker &&
                       !flash.lamp_input && !flash.maintenance);
                assert(src == PREF_MISSING && pref_encode(p) == pref_encode(def));
            } else assert(flash.network && flash.lighting && flash.ble);
            assert(flash.calibration && flash.other);
            assert(settings_erase() == ESP_OK && settings_erase() == ESP_OK);
            assert(!flash.marker && !flash.network && !flash.lighting && !flash.ble);
            // Simulate a fresh setup followed by a second ordinary boot.
            assert(hub_claim(HUB_SWITCHING));
            assert(settings_network_commit(7, "new", 3) == ESP_OK);
            hub_finish_switch();
            flash = durable;
            assert(settings_open(&p,&src) == ESP_OK && flash.network && !flash.marker);
            assert(src == PREF_MISSING && p.pct == 50 && p.k == 4000 && p.direction == 0);
            light_target_t target = {.brightness_pct = p.pct, .cct_k = p.k};
            sw2_t sw2 = {.report.last_direction = p.direction};
            for (int t = 0; t < 100; t += 10) sw2_scan(&sw2, &target, 0, t);
            assert(!target.on);
            // First long press after a real erase must not inherit the old +1.
            for (int t = 100; t < 1800; t += 10)
                sw2_scan(&sw2, &target, t < 1710 ? SW2_MIDDLE : 0, t);
            assert(target.on && target.brightness_pct == 50 && target.cct_k == 4500);
            assert(sw2.report.last_direction == 1 && sw2.report.holds == 1);
            assert(!flash.lighting && flash.network && !flash.marker);
        }
    }
    puts("PASS 22 NVS cut points, maintenance and lamp-input erase, setup and reboot");
    assert(hub_claim(HUB_SWITCHING) && !hub_claim(HUB_UPDATING) && !hub_claim(HUB_RESETTING));
    hub_ota_failed();
    assert(hub_operation() == HUB_SWITCHING);
    hub_finish_switch();
    assert(settings_network_commit(7, "late", 4) != ESP_OK);
    assert(settings_write_ota(chosen) == ESP_ERR_INVALID_STATE);
    assert(hub_claim(HUB_UPDATING) && !hub_claim(HUB_RESETTING));
    assert(!hub_claim(HUB_SWITCHING));
    hub_finish_switch();
    assert(hub_operation() == HUB_UPDATING);
    assert(settings_write(chosen) != ESP_OK && hub_ota_generation() == 1);
    assert(settings_write_ota(chosen) == ESP_OK && durable.lighting && durable.value == pref_encode(chosen));
    assert(settings_network_commit(7, "late", 4) != ESP_OK);
    hub_ota_failed();
    assert(hub_claim(HUB_RESETTING) && !hub_claim(HUB_UPDATING));
    assert(!hub_claim(HUB_SWITCHING));
    assert(!hub_claim(HUB_RESETTING) && settings_write(chosen) != ESP_OK);
    assert(settings_erase() == ESP_OK);
    assert(settings_network_commit(7, "late", 4) != ESP_OK && !durable.network);
    hub_ota_failed();
    assert(hub_operation() == HUB_RESETTING);
    puts("PASS mutually exclusive switch/OTA/reset, OTA preference flush and stale network writes blocked");
}

int main(void)
{
    preferences();
    buttons();
    recovery();
}

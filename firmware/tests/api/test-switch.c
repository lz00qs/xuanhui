#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "light-api.h"
#include "ble-protocol.h"
#include "homekit-policy.h"
#include "pd.h"
#include "settings.h"
#include "xuanhui-hub.h"

// Emulate the pins, supply and clock only. power_start runs the real lamp
// controller, including its ownership, reset, feedback and version checks.
static int64_t now, pd_age;
static unsigned keys, mv = 5000;
static lamp_input_t input = {.full_mw = 36000, .idle_mw = 1000, .min_pct = 60, .max_pct = 80};
static board_feedback_t pins;
static unsigned button_releases;

xh_pair_state_t network_pair_state(void) { return XH_PAIR_IDLE; }
bool network_pair_clear_bonds(void) { abort(); }
bool network_pair_granted(void) { return false; }
void network_pair_decide(bool accept) { (void)accept; abort(); }

void network_button_release(int64_t pressed_ms, unsigned held_ms)
{
    assert(!pins.en && !pins.warm && !pins.cool && xh_operation() == XH_NORMAL);
    assert(now >= pressed_ms + held_ms + SW1_RELEASE_MS);
    assert(pressed_ms < 11900); // A bouncing emergency stop cannot confirm maintenance.
    if (!button_releases) assert(pressed_ms == 2310 && held_ms == 120);
    ++button_releases;
}

int64_t esp_timer_get_time(void) { return now * 1000; }
void capture_log(const char *format, ...) { (void)format; }
unsigned board_keys(void) { return keys; }
esp_err_t board_feedback(board_feedback_t *out) { *out = pins; return ESP_OK; }
esp_err_t board_read_en(bool *out) { *out = pins.en; return ESP_OK; }
esp_err_t board_off(void) { pins = (board_feedback_t){0}; return ESP_OK; }
esp_err_t board_release_en(void)
{
    assert(!pins.en && !keys && mv >= 12000 && input.full_mw && xh_operation() == XH_NORMAL);
    pins.en = true;
    return ESP_OK;
}
esp_err_t board_set_pwm(uint32_t warm, uint32_t cool)
{
    assert(pins.en && warm + cool <= POWER_PERIOD);
    pins.warm = warm;
    pins.cool = cool;
    return ESP_OK;
}
esp_err_t board_set_pdm(pdm_plan_t p) { (void)p; return ESP_FAIL; }
lamp_input_t settings_lamp_input(void) { return input; }
void settings_snapshot(settings_report_t *out) { *out = (settings_report_t){.stored = XH_PREF_DEFAULT}; }
void pd_snapshot(pd_report_t *out)
{
    *out = (pd_report_t){.status = {
        .state = PD_INFERRED, .sampled_ms = now - pd_age, .requested_mv = mv, .available_ma = 3000,
        .raw = {.address = 0x22, .protocol = PD_ACTIVE, .current_50ma = 60},
        .caps = {.count = 1, .best = 1, .objects = {{.mv = mv, .ma = 3000}}},
    }};
}

static light_view_t view(void)
{
    light_view_t v;
    assert(power_light_view(NULL, &v));
    return v;
}

static size_t attempts, fail_at, live;

static void *response_alloc(size_t size)
{
    if (++attempts == fail_at) return NULL;
    void *ptr = malloc(size);
    assert(ptr);
    ++live;
    return ptr;
}

static void response_free(void *ptr)
{
    assert(!ptr || live);
    if (ptr) --live;
    free(ptr);
}

static void check_keys(const cJSON *object)
{
    const cJSON *value;
    cJSON_ArrayForEach(value, object) {
        assert(value->string && (value->type & cJSON_StringIsConst));
        if (cJSON_IsObject(value)) check_keys(value);
    }
}

static void check_response_memory(const light_view_t *v)
{
    cJSON_Hooks hooks = {.malloc_fn = response_alloc, .free_fn = response_free};
    cJSON_InitHooks(&hooks);
    attempts = 0;
    cJSON *r = light_response(v, "test", now);
    assert(r);
    check_keys(r);
    const size_t total = attempts;
    cJSON_Delete(r);
    assert(!live);
    for (fail_at = 1; fail_at <= total; ++fail_at) {
        attempts = 0;
        assert(!light_response(v, "test", now) && !live);
    }
    fail_at = 0;
    cJSON_InitHooks(NULL);
}

static void check_ble_frames(void)
{
    light_patch_t patch;
    const uint8_t command[] = {0xff, 0, 0x8c, 0x0a};
    assert(!xh_ble_decode(NULL, 4, &patch));
    assert(!xh_ble_decode(command, 3, &patch) && !xh_ble_decode(command, 5, &patch));
    assert(xh_ble_decode(command, 4, &patch));
    assert(!patch.set_on && !patch.brightness && patch.cct_k == 2700);
    for (unsigned k = 0; k <= UINT16_MAX; ++k) {
        uint8_t data[] = {0xff, 0, k, k >> 8};
        assert(xh_ble_decode(data, 4, &patch) == (k >= 2700 && k <= 5000));
    }
    for (unsigned byte = 0; byte <= UINT8_MAX; ++byte) {
        uint8_t on[] = {byte, 100, 0, 0}, level[] = {0xff, byte, 0, 0};
        assert(xh_ble_decode(on, 4, &patch) == (byte <= 1 || byte == 255));
        assert(xh_ble_decode(level, 4, &patch) == (byte >= 1 && byte <= 100));
    }
    const uint8_t expected[] = {1, 77, 0x88, 0x13, 8, 7, 6, 5, 4, 3, 2, 1};
    uint8_t state[XH_BLE_STATE_BYTES];
    xh_ble_encode(state, (light_target_t){.on=true, .brightness_pct=77, .cct_k=5000},
                  UINT64_C(0x0102030405060708));
    assert(sizeof(state) == sizeof(expected) && !memcmp(state, expected, sizeof(state)));
    puts("PASS BLE v1 frame lengths, optional fields, ranges and 64-bit state");
}

static void check_switch(bool ready)
{
    light_view_t v = view();
    assert(!v.target.on && v.web_start_ready == ready);
    check_response_memory(&v);
    cJSON *r = light_response(&v, "test", now);
    cJSON *p = cJSON_GetObjectItemCaseSensitive(r, "power");
    assert(cJSON_IsFalse(cJSON_GetObjectItemCaseSensitive(p, "local_start")));
    assert(cJSON_IsNumber(cJSON_GetObjectItemCaseSensitive(p, "pwm_cap_counts")));
    assert(cJSON_GetNumberValue(cJSON_GetObjectItemCaseSensitive(p, "min_pct")) ==
           lamp_input_defaults(input).min_pct);
    assert(cJSON_GetNumberValue(cJSON_GetObjectItemCaseSensitive(p, "max_pct")) ==
           lamp_input_defaults(input).max_pct);
    cJSON *can_start = cJSON_GetObjectItemCaseSensitive(p, "web_start_ready");
    assert(cJSON_IsBool(can_start) && !!cJSON_IsTrue(can_start) == ready);
    cJSON_Delete(r);
    if (!ready) {
        homekit_write_t w = {0};
        assert(homekit_field(&w, HK_BRIGHTNESS, 7) && homekit_field(&w, HK_ON, 1));
        light_patch_t on = homekit_patch(&w);
        light_view_t ignored;
        assert(!power_light_view(&on, &ignored));
        const uint8_t control[] = {1, 70, 0x88, 0x13};
        assert(xh_ble_decode(control, sizeof(control), &on));
        assert(!power_light_view(&on, &ignored));
        light_view_t after = view();
        assert(v.version == after.version && light_same(v.target, after.target));
    }
}

static void post(bool on)
{
    light_patch_t patch;
    const char *body = on ? "{\"on\":true}" : "{\"on\":false}";
    assert(light_parse(body, strlen(body), &patch));
    light_view_t before = view(), v;
    assert(power_light_view(&patch, &v));
    assert(v.target.on == on && v.version == before.version + (before.target.on != on));
    assert(v.target.brightness_pct == before.target.brightness_pct &&
           v.target.cct_k == before.target.cct_k);
    if (on) assert(!v.web_start_ready);
}

static void check_presets(void)
{
    // The saved 50% falls below the initial minimum. No power-on or synthetic
    // target revision should be needed to restore a valid preset.
    light_view_t v = view();
    assert(!v.target.on && v.version == 1 && v.target.brightness_pct == 60);
    assert(v.output.wheel.intent.brightness_pct == 60 && v.output.light.target.brightness_pct == 60);
    check_ble_frames();
    const uint8_t max_level[] = {0xff, 100, 0, 0};
    light_patch_t patch;
    assert(xh_ble_decode(max_level, sizeof(max_level), &patch));
    assert(power_light_view(&patch, &v) && v.target.brightness_pct == 80 && v.version == 2);
    assert(power_light_view(&patch, &v) && v.target.brightness_pct == 80 && v.version == 2);
    patch.brightness = 1;
    assert(power_light_view(&patch, &v) && v.target.brightness_pct == 60 && v.version == 3);
    assert(!light_set_brightness(101) && !light_set_brightness(0));
    assert(light_set_brightness(90) && view().target.brightness_pct == 80);
    assert(light_set_brightness(25) && view().target.brightness_pct == 60);
    input.min_pct = 10;
    input.max_pct = 30;
    v = view(); // The first GET after a save may precede the next scan.
    assert(!v.target.on && v.version == 6 && v.target.brightness_pct == 30);
    assert(v.min_pct == 10 && v.max_pct == 30 && !pins.en);
}

void vTaskDelay(unsigned ms)
{
    assert(ms == POWER_TICK_MS && now <= 16810);
    switch (now) {
    case 1700: assert(!power_identify()); check_switch(false); check_presets(); post(false); mv = 9000; break;
    case 1710:
        assert(view().output.wheel.intent.brightness_pct == 30 && view().applied_version == 6);
        input.min_pct = 97;
        input.max_pct = 98;
        break;
    case 1720:
        // A changed range also takes effect with no Web client polling.
        assert(view().applied_version == 7 && view().output.wheel.intent.brightness_pct == 97);
        assert(!view().target.on && !pins.en);
        puts("PASS clamp on boot, Web writes, setters, immediate GET and offline range change");
        break;
    case 2300: keys = BOARD_BOOT; break;
    case 2420: keys = 0; break;
    case 2620: assert(!button_releases); break;
    case 2630: assert(button_releases == 1); break;
    case 3400: check_switch(false); mv = 20000; input = (lamp_input_t){0}; break;
    case 5100:
        check_switch(false);
        input = (lamp_input_t){.full_mw = 36000, .idle_mw = 1000, .min_pct = 97, .max_pct = 98};
        break;
    case 6600: check_switch(false); break;
    case 6610:
        check_switch(true);
        now += 81;
        check_switch(false); // Stalled control task.
        now -= 81;
        assert(!light_set_power(true) && !light_toggle());
        assert(xh_claim(XH_SWITCHING));
        check_switch(false);
        xh_finish_switch();
        check_switch(true);
        post(true);
        mv = 12000; // Different valid PDO appears before EN can be released.
        break;
    case 6620: check_switch(false); assert(!pins.en); break;
    case 8190: pd_age = 290; break;
    case 8200:
        check_switch(true);
        now += 10;
        check_switch(false); // PD sample expired before the next tick.
        now -= 10;
        pd_age = 0;
        assert(!pins.en);
        puts("PASS 5/9 V, unset watts, stale control/PD, switching and no queued ON across a PD change");
        post(true);
        keys = BOARD_BOOT;
        break;
    case 8210: check_switch(false); assert(!pins.en); break;
    case 8300: check_switch(false); keys = 0; break;
    case 8400: check_switch(false); break;
    case 8600: check_switch(true); keys = WHEEL_MIDDLE; break;
    case 8610: check_switch(false); break;
    case 8700: check_switch(false); post(false); keys = 0; break;
    case 8800: check_switch(true); post(true); assert(xh_claim(XH_UPDATING)); break;
    case 8900: check_switch(false); xh_ota_failed(); break;
    case 9200:
        check_switch(true);
        assert(!pins.en);
        puts("PASS BOOT at start, SW1 release, held wheel cancellation and OTA before first tick");
        post(true); post(true); post(false);
        break;
    case 9300: {
        check_switch(true);
        assert(!pins.en);
        homekit_write_t w = {0};
        assert(homekit_field(&w, HK_TEMPERATURE, 250) && homekit_field(&w, HK_ON, 1) &&
               homekit_field(&w, HK_BRIGHTNESS, 2));
        light_patch_t p = homekit_patch(&w);
        light_view_t v = view();
        uint64_t version = v.version;
        assert(power_light_view(&p, &v) && v.version == version + 1);
        assert(v.target.brightness_pct == 97 && v.target.on && v.target.cct_k == 4000);
        assert(power_light_view(&p, &v) && v.version == version + 1);
        puts("PASS HAP admission, atomic clamped response and idempotence");
        break;
    }
    case 10200:
        assert(pins.en && pins.warm && pins.cool && view().target.on);
        assert(view().target.brightness_pct == 97);
        assert(view().output.limit.reason == POWER_LAMP_INPUT_LIMITED);
        assert(pins.warm + pins.cool <= view().output.sample_pwm_cap);
        post(true);
        keys = WHEEL_RIGHT;
        break;
    case 10260: keys = 0; break;
    case 10340:
        assert(view().target.brightness_pct == 98 && view().output.wheel.intent.brightness_pct == 98);
        puts("PASS PD below the user minimum still caps output, wheel tap stops at user maximum");
        post(false);
        check_switch(false);
        break;
    case 10900: check_switch(true); assert(!pins.en); post(true); break;
    case 11900: assert(pins.en && pins.warm && pins.cool); keys = BOARD_BOOT; break;
    case 11910: check_switch(false); assert(!pins.en); keys = 0; break;
    case 11920: keys = BOARD_BOOT; break;
    case 11960: keys = 0; break;
    case 12200:
        check_switch(true);
        assert(!pins.en);
        puts("PASS idempotent Web ON/OFF, fade, immediate physical stop and no automatic restart");
        post(true);
        break;
    case 13200: assert(pins.en && pins.warm && pins.cool); mv = 9000; break;
    case 13210: assert(!pins.en && view().target.on); post(false); mv = 20000; break;
    case 15000:
        check_switch(true);
        assert(!pins.en && power_identify() && !power_identify());
        break;
    case 16000:
        assert(pins.en && pins.warm + pins.cool == 342);
        assert(!view().target.on && view().target.brightness_pct == 98);
        break;
    case 16800:
        check_switch(true);
        assert(!pins.en && !pins.warm && !pins.cool);
        puts("PASS HAP Identify obeys admission, never changes memory and turns off");
        pins.en = true;
        break;
    case 16810:
        assert(!pins.en && view().output.state == POWER_BOARD_FAULT);
        check_switch(false);
        puts("PASS OFF cancels PD recovery, EN feedback fault rejects new starts");
        exit(0);
    }
    now += ms;
}

int main(void)
{
    power_start();
    return 1;
}

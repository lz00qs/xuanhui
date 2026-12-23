#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "light-api.h"
#include "web-session.h"

static void sessions(void)
{
    web_session_t s = {0};
    char token[49] = {0};
    memset(token, 'a', 48);
    assert(!session_accepts(&s, token, 0));
    session_issue(&s, token, 100);
    assert(!session_accepts(&s, "", 100));
    assert(session_accepts(&s, token, 100 + XH_WEB_SESSION_US - 1));
    assert(!session_accepts(&s, token, 100 + XH_WEB_SESSION_US));
    char replacement[49] = {0};
    memset(replacement, 'b', 48);
    session_issue(&s, replacement, XH_WEB_SESSION_US + 200);
    assert(!session_accepts(&s, token, XH_WEB_SESSION_US + 201));
    assert(session_accepts(&s, replacement, XH_WEB_SESSION_US + 201));
    s = (web_session_t){0};
    assert(!session_accepts(&s, replacement, XH_WEB_SESSION_US + 202));
    puts("PASS expiry at 3600 s, replacement and revocation");
}

static void requests(void)
{
    const char *bad[] = {
        "", "{}", "true", "[]", "{\"on\":1}", "{\"on\":null}", "{\"on\":\"true\"}",
        "{\"on\":false,\"on\":true}", "{\"brightness\":1,\"brightness\":20}",
        "{\"cct_k\":2700,\"cct_k\":2900}", "{\"on\":false,\"other\":3}",
        "{\"On\":true}", "{\"brightness\":0}", "{\"brightness\":101}", "{\"brightness\":-2}",
        "{\"brightness\":1.5}", "{\"brightness\":1e1}", "{\"brightness\":01}",
        "{\"brightness\":999999999999999999999999}", "{\"brightness\":true}",
        "{\"on\":true,\"cct_k\":2699}", "{\"on\":false,\"cct_k\":5001}",
        "{\"on\":true,}", "{\"on\":false}[]", "{\"on\\u0000\":true}", "{\"on\":{}}",
    };
    light_patch_t p = {.brightness = 67};
    for (unsigned i = 0; i < sizeof(bad)/sizeof(*bad); ++i) {
        assert(!light_parse(bad[i], strlen(bad[i]), &p));
        assert(!p.set_on && !p.cct_k && p.brightness == 67);
    }
    const char nul[] = "{\"on\":true}\0x";
    assert(!light_parse(nul, sizeof(nul)-1, &p));
    char body[LIGHT_BODY_MAX+1];
    memset(body, ' ', sizeof(body));
    const char *value = " \r\n {\"brightness\" : 100 , \"cct_k\" : 2700,\t\"on\": true }";
    memcpy(body, value, strlen(value));
    for (size_t n = 0; n < strlen(value); n++) assert(!light_parse(body, n, &p));
    assert(!light_parse(body, sizeof(body), &p));
    assert(light_parse(body, LIGHT_BODY_MAX, &p));
    light_target_t t = XH_LIGHT_DEFAULT_TARGET;
    assert(light_patch(&t, p) && t.on && t.brightness_pct == 100 && t.cct_k == 2700);
    light_target_t saved = t;
    assert(!light_patch(&t, (light_patch_t){.set_on = true, .brightness = 4, .cct_k = 5001}));
    assert(light_same(t, saved));
    assert(light_patch(&t, p) && light_same(t, saved));
    assert(light_patch(&t, (light_patch_t){.set_on = true}) && !t.on);
    assert(light_patch(&t, (light_patch_t){.cct_k = 5000, .brightness = 1}));
    assert(!t.on && t.brightness_pct == 1 && t.cct_k == 5000);
    puts("PASS atomic rejection, literal types, truncation, duplicate keys, bounds and idempotence");

    wheel_t wheel = {0};
    for (int i = 0; i <= 200; i += 10)
        wheel_scan(&wheel, &t, i >= 80 && i < 160 ? WHEEL_RIGHT : 0, i);
    assert(t.on && t.brightness_pct == 6 && wheel.report.right == 1);
    assert(light_patch(&t, (light_patch_t){.cct_k = 3500}));
    for (unsigned i = 0; i < 10000; ++i)
        assert(light_patch(&t, (light_patch_t){.brightness = i % 100 + 1}));
    wheel_scan(&wheel, &t, 0, 210);
    assert(wheel.report.intent.on && t.brightness_pct == 100 && t.cct_k == 3500);
    puts("PASS wheel and 10000 partial updates before next control tick preserve last intent");
}

static board_feedback_t pins;

esp_err_t board_feedback(board_feedback_t *out) { *out = pins; return ESP_OK; }
esp_err_t board_read_en(bool *out) { *out = pins.en; return ESP_OK; }
esp_err_t board_off(void) { pins = (board_feedback_t){0}; return ESP_OK; }
esp_err_t board_release_en(void) { pins.en = true; return ESP_OK; }
esp_err_t board_set_pwm(uint32_t warm, uint32_t cool)
{
    assert(pins.en && warm + cool <= POWER_PERIOD);
    pins.warm = warm;
    pins.cool = cool;
    return ESP_OK;
}

#define XH_FIELD cJSON_GetObjectItemCaseSensitive

static void supplies(void)
{
    // Synthetic profiles exercise a real fade, asymmetric derating and readback.
    // These values are never linked into either device image.
    power_config_t cfg = {.cable_ma = 3000};
    power_control_t ctl = {0};
    light_view_t v = {.target = {.on = true, .brightness_pct = 90, .cct_k = 3500},
                      .version = 4, .applied_version = 4};
    int64_t now = 0;
    for (unsigned step = 0; step < 3; step++) {
        bool weak = step == 1;
        unsigned mv = weak ? 5000 : 20000, ma = weak ? 2000 : 3000;
        cfg.profiles[pd_voltage_code(mv)] = (power_profile_t){
            .nominal_mv = mv, .safe_mv = mv, .board_ma = 3000, .efficiency_permille = 800,
            .continuous_mw = 60000, .system_mw = 2000, .warm_full_mw = 30000,
            .cool_full_mw = 32000, .warm_min = 3, .cool_min = 4,
            .boost_settle_ms = 50, .verified = true,
        };
        v.supply = (pd_status_t){
            .state = PD_INFERRED, .raw = {.address = 0x22, .protocol = 0x88, .current_50ma = ma/50},
            .available_ma = ma, .floor_mv = mv, .inferred_mv = mv, .requested_mv = mv,
            .caps = {.count = 1, .best = 1, .objects = {{.mv = mv, .ma = ma}}},
        };
        for (int tick = 0; tick < 160; ++tick) {
            now += POWER_TICK_MS;
            v.supply.sampled_ms = now;
            power_light_step(&ctl, &cfg, &v.supply, v.target, now);
            if (!tick) assert(!pins.en && !pins.warm && !pins.cool);
        }
        v.output = ctl.report;
        cJSON *r = light_response(&v, "test", now);
        cJSON *p = XH_FIELD(r, "power"), *o = XH_FIELD(r, "output");
        assert(XH_FIELD(r, "brightness")->valueint == 90 && XH_FIELD(r, "version")->valueint == 4);
        assert(XH_FIELD(p, "requested_mv")->valueint == (int)mv && cJSON_IsTrue(XH_FIELD(o, "active")));
        assert(cJSON_IsNull(XH_FIELD(p, "measured_vbus_mv")) && cJSON_IsNull(XH_FIELD(p, "measured_input_ma")));
        int budget = XH_FIELD(p, "led_budget_mw")->valueint, scale = XH_FIELD(p, "scale_ppm")->valueint;
        assert(budget == (weak ? 5600 : 41600));
        assert(weak ? scale > 0 && scale < POWER_PPM : scale == POWER_PPM);
        assert(XH_FIELD(p, "estimated_led_mw")->valueint <= budget);
        assert(!strcmp(XH_FIELD(p, "reason")->valuestring, weak ? "power_limit" : "ok"));
        assert(XH_FIELD(o, "warm_count")->valueint == (int)pins.warm);
        assert(XH_FIELD(o, "cool_count")->valueint == (int)pins.cool);
        printf("PASS 90%% 3500 K %u mV -> %d mW scale=%d ppm %s\n",
               mv, budget, scale, XH_FIELD(p, "reason")->valuestring);
        cJSON_Delete(r);
    }
    ++v.version;
    v.target.on = false;
    cJSON *r = light_response(&v, "test", now + PD_STALE_MS);
    cJSON *p = XH_FIELD(r, "power");
    assert(cJSON_IsTrue(XH_FIELD(r,"pending")) && cJSON_IsNull(XH_FIELD(XH_FIELD(r,"output"), "warm_count")));
    assert(cJSON_IsNull(XH_FIELD(p, "requested_mv")) && cJSON_IsNull(XH_FIELD(p, "available_ma")));
    assert(!XH_FIELD(p, "led_budget_mw")->valueint && !XH_FIELD(p, "scale_ppm")->valueint);
    assert(!strcmp(XH_FIELD(p, "protocol")->valuestring, "unknown"));
    cJSON_Delete(r);
    puts("PASS stale feedback, stale supply and pending intent");
}

int main(void)
{
    sessions();
    requests();
    supplies();
}

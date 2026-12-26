#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "light-api.h"
#include "web-json.h"
#include "web-session.h"

static void sessions(void)
{
    web_session_pool_t p = {0};
    char t1[49] = {0}, t2[49] = {0}, t3[49] = {0}, t4[49] = {0}, t5[49] = {0};
    memset(t1, 'a', 48);
    memset(t2, 'b', 48);
    memset(t3, 'c', 48);
    memset(t4, 'd', 48);
    memset(t5, 'e', 48);

    // Unissued, empty and negative-time tokens are rejected.
    assert(!session_accepts(&p, t1, 0, 0));
    assert(!session_accepts(&p, "", 0, 0));
    assert(!session_revoke(&p, t1, 0, 0));

    // Sliding idle expiry: activity before 3600 s renews TTL for another 3600 s.
    session_issue(&p, t1, 100, 0);
    assert(!session_accepts(&p, "", 100, 0));
    assert(!session_accepts(&p, t1, -1, 0));
    int64_t renew_at = 100 + XH_WEB_SESSION_US - 1;
    assert(session_accepts(&p, t1, renew_at, 0));
    assert(session_accepts(&p, t1, renew_at + XH_WEB_SESSION_US - 1, 0));
    // Re-issue t1 fresh and verify hard expiry after 3600 s of complete inactivity.
    p = (web_session_pool_t){0};
    session_issue(&p, t1, 100, 0);
    assert(!session_accepts(&p, t1, 100 + XH_WEB_SESSION_US, 0));

    // Multi-session coexistence (4 slots) + LRU eviction on the 5th session.
    p = (web_session_pool_t){0};
    session_issue(&p, t1, 100, 0);
    session_issue(&p, t2, 200, 0);
    session_issue(&p, t3, 300, 0);
    session_issue(&p, t4, 400, 0);
    // Touch t1 at 500 so t2 becomes least-recently-used.
    assert(session_accepts(&p, t1, 500, 0));
    session_issue(&p, t5, 600, 0);
    assert(session_accepts(&p, t1, 601, 0));
    assert(!session_accepts(&p, t2, 601, 0));
    assert(session_accepts(&p, t3, 601, 0));
    assert(session_accepts(&p, t4, 601, 0));
    assert(session_accepts(&p, t5, 601, 0));

    // Single-token revocation only removes the caller's session.
    assert(session_revoke(&p, t3, 700, 0));
    assert(!session_revoke(&p, t3, 701, 0));
    assert(!session_accepts(&p, t3, 701, 0));
    assert(session_accepts(&p, t1, 701, 0));
    assert(session_accepts(&p, t4, 701, 0));
    assert(session_accepts(&p, t5, 701, 0));

    // Full clear (factory reset) revokes every session.
    p = (web_session_pool_t){0};
    assert(!session_accepts(&p, t1, 702, 0));
    assert(!session_accepts(&p, t4, 702, 0));
    assert(!session_accepts(&p, t5, 702, 0));
    puts("PASS sliding 3600 s TTL, 4-slot LRU pool, per-token revoke and full clear");

    // LAN and both BLE links use the same pool. Cross-scope requests must
    // neither renew TTL nor revoke another client's token.
    const uint64_t phone = 1, mac = UINT64_C(0x100000001);
    session_issue(&p, t1, 100, 0);
    session_issue(&p, t2, 200, phone);
    session_issue(&p, t3, 300, mac);
    session_issue(&p, t4, 400, phone);
    assert(!session_accepts(&p, t1, 501, phone));
    assert(!session_accepts(&p, t2, 502, 0));
    assert(!session_accepts(&p, t3, 503, phone));
    assert(!session_revoke(&p, t1, 504, mac));
    assert(!session_revoke(&p, t2, 505, 0));
    assert(!session_revoke(&p, t2, 506, mac));
    assert(session_accepts(&p, t2, 507, phone));
    assert(session_accepts(&p, t3, 508, mac));
    assert(session_accepts(&p, t4, 509, phone));
    session_clear_ble_scope(&p, 0);
    assert(p.slots[0].active && p.slots[0].used_us == 100);
    session_clear_ble_scope(&p, phone);
    assert(!session_accepts(&p, t2, 510, phone));
    assert(!session_accepts(&p, t4, 511, phone));
    assert(session_revoke(&p, t3, 512, mac));
    assert(!session_accepts(&p, t3, 513, mac));
    assert(!session_accepts(&p, t1, 100 + XH_WEB_SESSION_US, 0));
    for (size_t i = 0; i < XH_WEB_SESSION_SLOTS; ++i)
        assert(!p.slots[i].active && !p.slots[i].scope && !p.slots[i].key[0]);
    puts("PASS scoped LAN/BLE sessions, denied cross-source refresh and logout, link-wide purge");
}

static void requests(void)
{
    const char request[] = "{\"body\":{\"device_name\":\"\\u706f\\ud83d\\udca1\\\\u0000\"}}";
    assert(bounded_json(request, sizeof(request) - 1));
    cJSON *msg = cJSON_ParseWithOpts(request, NULL, true);
    cJSON *settings = cJSON_GetObjectItemCaseSensitive(msg, "body");
    const char *name = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(settings, "device_name"));
    assert(name && !strcmp(name, "灯💡\\u0000"));
    cJSON_Delete(msg);
    const char *truncated[] = {
        "{\"device_name\":\"A\\u0000B\"}", "{\"device_name\\u0000x\":\"A\"}",
        "{\"body\":{\"device_name\":\"A\\u12x4B\"}}", "\"\\u", "\"\\u123", "[[[[[0]]]]]",
    };
    for (size_t i = 0; i < sizeof(truncated)/sizeof(truncated[0]); ++i)
        assert(!bounded_json(truncated[i], strlen(truncated[i])));
    const char raw_nul[] = "{\"device_name\":\"A\0B\"}";
    assert(!bounded_json(raw_nul, sizeof(raw_nul) - 1));
    puts("PASS management JSON depth, embedded NUL, malformed and literal escapes");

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

static void bluetooth_requests(void)
{
    const char *peers[] = {NULL, "0-112233445566", "1-112233445566"};
    for (unsigned i = 0; i < sizeof(peers) / sizeof(*peers); ++i) {
        cJSON *o = cJSON_CreateObject();
        assert(o && status_identity(o, "aabbccddeeff", peers[i]));
        assert(!strcmp(cJSON_GetStringValue(XH_FIELD(o, "device_id")), "aabbccddeeff"));
        if (peers[i]) {
            assert(!strcmp(cJSON_GetStringValue(XH_FIELD(o, "ble_peer_id")), peers[i]));
            assert(cJSON_IsTrue(XH_FIELD(o, "ble_client_name")));
        } else {
            assert(!XH_FIELD(o, "ble_peer_id") && !XH_FIELD(o, "ble_client_name"));
        }
        cJSON_Delete(o);
    }
    puts("PASS LAN status excludes BLE identity, bonded status preserves peer address type");

    const struct { const char *json; xh_ble_action_t action; } cases[] = {
        {"{\"pair\":true}", XH_BLE_START},
        {"{\"pair\":false}", XH_BLE_STOP},
        {"{\"remove\":\"1-112233445566\",\"confirm\":true}", XH_BLE_REMOVE},
        {"{\"confirm\":true,\"clear\":true}", XH_BLE_CLEAR},
        {"{\"id\":\"1-112233445566\",\"note\":\"书房 [Mac] {1}\"}", XH_BLE_NOTE},
        {"{\"note\":\"\",\"id\":\"1-112233445566\"}", XH_BLE_NOTE},
        {"{\"id\":\"1-112233445566\",\"note\":\"\\n\"}", XH_BLE_INVALID},
        {"{\"id\":\"1-112233445566\",\"note\":null}", XH_BLE_INVALID},
        {"{\"id\":\"1-112233445566\",\"note\":\" \"}", XH_BLE_INVALID},
        {"{\"id\":\"1-112233445566\",\"note\":\"a\",\"note\":\"b\"}", XH_BLE_INVALID},
        {"{\"id\":\"1-112233445566\",\"name\":\"other\"}", XH_BLE_INVALID},
        {"{\"remove\":\"1-112233445566\",\"note\":\"注\"}", XH_BLE_INVALID},
        {"{\"clear\":true,\"note\":\"注\"}", XH_BLE_INVALID},
        {"{\"remove\":\"1-112233445566\"}", XH_BLE_INVALID},
        {"{\"remove\":true,\"confirm\":true}", XH_BLE_INVALID},
        {"{\"remove\":\"\",\"confirm\":true}", XH_BLE_INVALID},
        {"{\"clear\":true,\"confirm\":1}", XH_BLE_INVALID},
        {"{\"pair\":false,\"pair\":true}", XH_BLE_INVALID},
        {"{\"pair\":true,\"confirm\":true}", XH_BLE_INVALID},
        {"{\"remove\":\"1-112233445566\",\"clear\":true,\"confirm\":true}", XH_BLE_INVALID},
    };
    for (unsigned i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const char *id = NULL, *note = NULL;
        cJSON *body = cJSON_ParseWithOpts(cases[i].json, NULL, true);
        assert(body && ble_action(body, &id, &note) == cases[i].action);
        if (cases[i].action == XH_BLE_REMOVE || cases[i].action == XH_BLE_NOTE)
            assert(!strcmp(id, "1-112233445566"));
        if (cases[i].action == XH_BLE_NOTE) assert(note && (!*note || !strcmp(note, "书房 [Mac] {1}")));
        assert(!ble_client_name(body));
        cJSON_Delete(body);
    }
    const char *names[] = {
        "{\"name\":\"书房电脑 💻\"}", "{\"name\":\"\"}", "{\"name\":\"   \"}",
        "{\"name\":\"a\",\"id\":\"1-112233445566\"}", "{\"name\":\"a\",\"note\":\"b\"}",
        "{\"name\":\"a\",\"name\":\"b\"}", "{\"name\":true}", "{\"name\":\"a\\rb\"}",
        "{\"name\":\"1234567890123456789012345678901234567890123456789\"}",
    };
    for (unsigned i = 0; i < sizeof(names)/sizeof(*names); ++i) {
        cJSON *body = cJSON_ParseWithOpts(names[i], NULL, true);
        assert(body);
        const char *name = ble_client_name(body);
        if (!i) assert(name && !strcmp(name, "书房电脑 💻"));
        else assert(!name);
        cJSON_Delete(body);
    }
    puts("PASS BLE self-report accepts only a name, administrator note is independent and clearable");
    puts("PASS Bluetooth management command shape and explicit deletion confirmation");
}

int main(void)
{
    sessions();
    requests();
    bluetooth_requests();
    supplies();
}

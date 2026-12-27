#include "identity.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "xuanhui-hub.h"
#include "pd.h"
#include "power.h"
#include "scan-diag.h"
#include "settings.h"
#include "light-api.h"
#include "freertos/FreeRTOS.h"
#include "cJSON.h"
#include "esp_app_desc.h"
#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "web-session.h"
#include "web-json.h"
#include "psa/crypto.h"
#include "web-assets.h"
#ifdef XH_BLE_CONTROL
#include "ble-control.h"
#include "ble-management.h"
static httpd_handle_t web_server;
static xh_management_t *management;
static const char *management_token;

#endif
#ifdef XH_SCAN_AB
#include "ble-lab.h"
#include "lwip/sockets.h"
#endif
#ifndef XH_LOAD_BENCH
#include "lamp-control.h"
#include "homekit.h"
#include "esp_system.h"
#endif
#ifdef XH_LOAD_BENCH
#include "bench.h"
static bool update_accepted;
#endif

static web_session_pool_t sessions;
static char boot_id[17];
static int64_t next_login;
static portMUX_TYPE session_lock = portMUX_INITIALIZER_UNLOCKED;

void web_forget_session(void)
{
    portENTER_CRITICAL(&session_lock);
    sessions = (web_session_pool_t){0};
    portEXIT_CRITICAL(&session_lock);
}

#ifdef XH_BLE_CONTROL
void web_forget_ble_sessions(uint64_t scope)
{
    portENTER_CRITICAL(&session_lock);
    session_clear_ble_scope(&sessions, scope);
    portEXIT_CRITICAL(&session_lock);
}
#endif

// Check attachment under session_lock, including after password derivation.
static bool request_scope(httpd_req_t *r, uint64_t *scope)
{
    if (xh_operation() == XH_RESETTING) return false;
    if (r) {
        *scope = 0;
        return true;
    }
#ifdef XH_BLE_CONTROL
    if (management && management->scope && management_attached(management) && network_ble_enabled()) {
        *scope = management->scope;
        return true;
    }
#endif
    return false;
}

#ifdef XH_BLE_CONTROL
// The GATT handler pins this identity from the encrypted bond when it
// receives the first frame. No administrator token or JSON field selects it.
static const char *request_peer_id(void)
{
    uint64_t scope;
    if (!request_scope(NULL, &scope) || !xh_ble_peer_id_valid(management->peer_id)) return NULL;
    return management->peer_id;
}
#endif

static bool request_english(httpd_req_t *r)
{
    if (!r) return false;
    char language[sizeof("en")];
    return httpd_req_get_hdr_value_str(r, "X-XH-Language", language, sizeof(language)) == ESP_OK &&
           !strcmp(language, "en");
}

esp_err_t web_error(httpd_req_t *r, const char *code, const char *zh, const char *en)
{
    const char *msg = request_english(r) ? en : zh;
#ifdef XH_BLE_CONTROL
    if (!r) {
        management->code = atoi(code);
        management->reply = strdup(msg);
        return ESP_OK;
    }
#endif
    httpd_resp_set_status(r, code);
    httpd_resp_set_type(r, "text/plain; charset=utf-8");
    httpd_resp_set_hdr(r, "Vary", "X-XH-Language");
    esp_err_t sent = httpd_resp_sendstr(r, msg);
    // Never let HTTPD spend an unbounded time draining a stalled OTA body.
    return r->content_len > 2 * 1024 * 1024 || !strcmp(r->uri, "/api/ota") ? ESP_FAIL : sent;
}

static const char *request_token(httpd_req_t *r, char *buffer)
{
#ifdef XH_BLE_CONTROL
    if (!r) return management_token;
#endif
    return httpd_req_get_hdr_value_str(r, "X-XH-Session", buffer, XH_WEB_SESSION_KEY_LEN + 1) == ESP_OK ?
           buffer : NULL;
}

static bool authorized(httpd_req_t *r)
{
    char raw[XH_WEB_SESSION_KEY_LEN + 1];
    const char *token = request_token(r, raw);
    if (!token) return false;
    uint64_t scope;
    portENTER_CRITICAL(&session_lock);
    bool ok = request_scope(r, &scope) &&
              session_accepts(&sessions, token, esp_timer_get_time(), scope);
    portEXIT_CRITICAL(&session_lock);
    return ok;
}

static bool revoke_session(httpd_req_t *r)
{
    char raw[XH_WEB_SESSION_KEY_LEN + 1];
    const char *token = request_token(r, raw);
    if (!token) return false;
    uint64_t scope;
    portENTER_CRITICAL(&session_lock);
    bool ok = request_scope(r, &scope) &&
              session_revoke(&sessions, token, esp_timer_get_time(), scope);
    portEXIT_CRITICAL(&session_lock);
    return ok;
}

static esp_err_t json_reply(httpd_req_t *r, cJSON *object)
{
    char *json = object ? cJSON_PrintUnformatted(object) : NULL;
    cJSON_Delete(object);
#ifdef XH_BLE_CONTROL
    if (!r) {
        if (!json || strlen(json) > XH_REPLY_LIMIT) {
            cJSON_free(json);
            return web_error(r, "503 Service Unavailable", "无法生成管理响应", "");
        }
        management->reply = json;
        management->code = 200;
        return ESP_OK;
    }
#endif
#ifdef XH_SCAN_DIAG
    if (!strcmp(r->uri, "/api/scan")) scan_diag_mark("http-json-encoded", json ? ESP_OK : ESP_ERR_NO_MEM, 0);
#endif
    if (!json) return web_error(r, "503 Service Unavailable", "内存不足", "The device is out of memory.");
    httpd_resp_set_type(r, "application/json");
    httpd_resp_set_hdr(r, "Cache-Control", "no-store");
    esp_err_t err = httpd_resp_sendstr(r, json);
    cJSON_free(json);
    return err;
}

static bool derive_password(const char *password, const uint8_t salt[16], uint8_t out[32])
{
    psa_key_derivation_operation_t op = PSA_KEY_DERIVATION_OPERATION_INIT;
    bool ok = psa_key_derivation_setup(&op, PSA_ALG_PBKDF2_HMAC(PSA_ALG_SHA_256)) == PSA_SUCCESS &&
        psa_key_derivation_input_integer(&op, PSA_KEY_DERIVATION_INPUT_COST, 10000) == PSA_SUCCESS &&
        psa_key_derivation_input_bytes(&op, PSA_KEY_DERIVATION_INPUT_SALT, salt, 16) == PSA_SUCCESS &&
        psa_key_derivation_input_bytes(&op, PSA_KEY_DERIVATION_INPUT_PASSWORD,
                                      (const uint8_t *)password, strlen(password)) == PSA_SUCCESS &&
        psa_key_derivation_output_bytes(&op, out, 32) == PSA_SUCCESS;
    psa_key_derivation_abort(&op);
    return ok;
}

#ifndef XH_LOAD_BENCH
static cJSON *lamp_power_json(lamp_input_t input)
{
    cJSON *o = cJSON_CreateObject();
    if (!o || !cJSON_AddNumberToObject(o, "full_mw", input.full_mw) ||
        !cJSON_AddNumberToObject(o, "idle_mw", input.idle_mw) ||
        !cJSON_AddNumberToObject(o, "min_pct", input.min_pct) ||
        !cJSON_AddNumberToObject(o, "max_pct", input.max_pct)) {
        cJSON_Delete(o);
        return NULL;
    }
    return o;
}
#endif

static const char *network_error_message(network_error_t error, bool english)
{
    switch (error) {
    case XH_NETWORK_SAVE_FAILED:
        return english ? "Could not save the network settings. Please try again."
                       : "保存配置失败，请重试。";
    case XH_NETWORK_CONNECT_FAILED:
        return english ? "Could not connect. Check the Wi-Fi password, signal strength and router settings."
                       : "无法连接到此网络，请核对 Wi-Fi 密码、信号及路由器设置。";
    default:
        return "";
    }
}

static esp_err_t status_get(httpd_req_t *r)
{
    const char *peer_id = NULL;
#ifdef XH_BLE_CONTROL
    if (!r) {
        peer_id = request_peer_id();
        if (!peer_id) return web_error(NULL, "403 Forbidden", "蓝牙绑定不可用", "");
    }
#endif
    network_status_t net;
    network_status(&net);
    const esp_partition_t *target = esp_ota_get_next_update_partition(NULL);
    const esp_app_desc_t *app = esp_app_get_description();
    char hash[65];
    hex_encode(app->app_elf_sha256, sizeof(app->app_elf_sha256), hash);
    cJSON *o = cJSON_CreateObject();
    if (!o || !status_identity(o, xh_device_id(), peer_id)) {
        cJSON_Delete(o);
        return json_reply(r, NULL);
    }
    cJSON_AddBoolToObject(o, "configured", net.configured);
    bool authenticated = authorized(r);
    cJSON_AddBoolToObject(o, "authenticated", authenticated);
#ifdef XH_BLE_CONTROL
    cJSON_AddBoolToObject(o, "signed_ota", true);
    cJSON_AddBoolToObject(o, "admin_set", network_admin_set());
    cJSON_AddBoolToObject(o, "pair_mode", network_pair_state() != XH_PAIR_IDLE);
    cJSON_AddBoolToObject(o, "pair_ap", network_pair_ap());
    cJSON_AddBoolToObject(o, "setup_allowed", network_setup_allowed());
#ifdef XH_APP_TEST
    cJSON_AddBoolToObject(o, "app_test", true);
#endif
#ifdef XH_DEV_BOARD
    cJSON_AddBoolToObject(o, "dev_board", true);
#else
    cJSON_AddBoolToObject(o, "dev_board", false);
#endif
    if (authenticated) {
        char instance[XH_INSTANCE_NAME_MAX + 1], ble_name[XH_BLE_NAME_MAX + 1];
        xh_instance_name(instance);
        xh_ble_name(ble_name);
        if (!cJSON_AddStringToObject(o, "device_name", net.device_name) ||
            !cJSON_AddBoolToObject(o, "name_sync", true) ||
            !cJSON_AddStringToObject(o, "instance_name", instance) ||
            !cJSON_AddStringToObject(o, "ble_name", ble_name)) {
            cJSON_Delete(o);
            return json_reply(r, NULL);
        }
        xh_ble_status_t ble;
        xh_ble_status(&ble);
        cJSON_AddBoolToObject(o, "developer", xh_developer_enabled());
        cJSON_AddBoolToObject(o, "developer_pending", network_developer_pending());
        cJSON_AddBoolToObject(o, "ble_enabled", network_ble_enabled());
        cJSON_AddBoolToObject(o, "lan_enabled", network_lan_enabled());
        cJSON_AddNumberToObject(o, "ble_bonds", ble.bonds);
        cJSON_AddNumberToObject(o, "http_stack_free", uxTaskGetStackHighWaterMark(NULL));
    }
#endif
#ifndef XH_LOAD_BENCH
    if (authenticated) {
        cJSON_AddBoolToObject(o, "homekit", true);
#ifdef XH_BLE_CONTROL
        cJSON_AddBoolToObject(o, "ble", true);
#endif
        cJSON *lamp = lamp_power_json(settings_lamp_input());
        if (lamp && !cJSON_AddItemToObject(o, "lamp_power", lamp)) cJSON_Delete(lamp);
    }
#endif
    cJSON_AddBoolToObject(o, "connecting", net.connecting);
    cJSON_AddBoolToObject(o, "recovery_ap", net.recovery_ap);
    cJSON_AddStringToObject(o, "error", network_error_message(net.error, request_english(r)));
    cJSON_AddStringToObject(o, "ip", net.ip);
    cJSON_AddStringToObject(o, "ssid", net.ssid);
    cJSON_AddStringToObject(o, "hostname", xh_local_address());
    cJSON_AddStringToObject(o, "project", app->project_name);
    cJSON_AddStringToObject(o, "model", XH_MODEL);
    cJSON_AddStringToObject(o, "version", app->version);
    cJSON_AddStringToObject(o, "image", hash);
    cJSON_AddStringToObject(o, "boot", boot_id);
    cJSON_AddStringToObject(o, "slot", esp_ota_get_running_partition()->label);
    esp_ota_img_states_t image_state;
    cJSON_AddBoolToObject(o, "valid",
        esp_ota_get_state_partition(esp_ota_get_running_partition(), &image_state) == ESP_OK &&
        image_state == ESP_OTA_IMG_VALID);
    cJSON_AddStringToObject(o, "target", target ? target->label : "");
    cJSON_AddNumberToObject(o, "capacity", target ? target->size : 0);
    return json_reply(r, o);
}

static void pd_number(cJSON *o, const char *key, uint32_t value)
{
    if (value) cJSON_AddNumberToObject(o, key, value);
    else cJSON_AddNullToObject(o, key);
}

static void wheel_fields(cJSON *root, const wheel_report_t *s)
{
    // The diagnostic API uses PCB designators for both switches.
    cJSON *o = cJSON_AddObjectToObject(root, "sw2");
    if (!o) return;
    cJSON_AddBoolToObject(o, "on", s->intent.on);
    cJSON_AddNumberToObject(o, "pct", s->intent.brightness_pct);
    cJSON_AddNumberToObject(o, "k", s->intent.cct_k);
    cJSON_AddNumberToObject(o, "key", s->active);
    cJSON_AddBoolToObject(o, "blocked", s->blocked);
    cJSON_AddBoolToObject(o, "adjusting", s->adjusting);
    cJSON_AddNumberToObject(o, "direction", s->last_direction);
    cJSON_AddNumberToObject(o, "taps", s->taps);
    cJSON_AddNumberToObject(o, "holds", s->holds);
    cJSON_AddNumberToObject(o, "left", s->left);
    cJSON_AddNumberToObject(o, "right", s->right);
    cJSON_AddNumberToObject(o, "repeats", s->repeats);
    cJSON_AddNumberToObject(o, "conflicts", s->conflicts);
    cJSON_AddNumberToObject(o, "held_ms", s->held_ms);
    cJSON_AddNumberToObject(o, "release_ms", s->release_ms);
    cJSON_AddNumberToObject(o, "worst_release_ms", s->worst_release_ms);
}

static void settings_fields(cJSON *root, const reset_report_t *r)
{
    settings_report_t s;
    settings_snapshot(&s);
    cJSON *o = cJSON_AddObjectToObject(root, "memory");
    if (o) {
        cJSON_AddStringToObject(o, "boot_record", s.source == PREF_VALID ? "valid" :
                                s.source == PREF_MISSING ? "missing" : "invalid");
        cJSON_AddBoolToObject(o, "pending", s.pending);
        cJSON_AddNumberToObject(o, "writes", s.writes);
        cJSON_AddNumberToObject(o, "failures", s.failures);
        cJSON_AddNumberToObject(o, "pct", s.stored.pct);
        cJSON_AddNumberToObject(o, "k", s.stored.k);
        cJSON_AddNumberToObject(o, "direction", s.stored.direction);
    }
    o = cJSON_AddObjectToObject(root, "sw1");
    if (o) {
        cJSON_AddNumberToObject(o, "phase", r->phase);
        cJSON_AddStringToObject(o, "result", reset_event_name(r->result));
        cJSON_AddNumberToObject(o, "held_ms", r->held_ms);
        cJSON_AddBoolToObject(o, "rehearsal", r->rehearsal);
        cJSON_AddNumberToObject(o, "single", r->single);
        cJSON_AddNumberToObject(o, "double", r->twice);
        cJSON_AddNumberToObject(o, "cancelled", r->cancelled);
        cJSON_AddNumberToObject(o, "simulated", r->simulated);
    }
}

static void power_fields(cJSON *root)
{
    power_report_t p;
    power_snapshot(&p);
    wheel_fields(root, &p.wheel);
    settings_fields(root, &p.reset);
    int64_t age = esp_timer_get_time() / 1000 - p.updated_ms;
    const power_limit_t *l = &p.limit;
    bool fresh = p.feedback_valid && age >= 0 && age < PD_STALE_MS;
    if (fresh) cJSON_AddBoolToObject(root, "load_enabled",
                                    p.feedback.en && (p.feedback.warm || p.feedback.cool));
    else cJSON_AddNullToObject(root, "load_enabled");
    cJSON *light = cJSON_AddObjectToObject(root, "light");
    if (light) {
        const light_frame_t *f = &p.light;
        cJSON_AddBoolToObject(light, "selftest", light_selftest());
        cJSON_AddBoolToObject(light, "target_on", f->target.on);
        cJSON_AddNumberToObject(light, "target_pct", f->target.brightness_pct);
        cJSON_AddNumberToObject(light, "target_k", f->target.cct_k);
        cJSON_AddNumberToObject(light, "level_pct", f->level_pct);
        cJSON_AddNumberToObject(light, "frame_k", f->cct_k);
        cJSON_AddNumberToObject(light, "raw_warm", f->warm);
        cJSON_AddNumberToObject(light, "raw_cool", f->cool);
        cJSON_AddBoolToObject(light, "fading", f->fading);
        cJSON_AddBoolToObject(light, "waiting", f->waiting);
        cJSON_AddNullToObject(light, "measured_k");
    }
    cJSON *o = cJSON_AddObjectToObject(root, "power");
    if (!o) return;
    cJSON_AddStringToObject(o, "state", fresh || p.state == POWER_BOARD_FAULT ?
                            power_state_name(p.state) : "unavailable");
    cJSON_AddStringToObject(o, "reason", fresh ? power_reason_name(l->reason) : "unavailable");
    cJSON_AddStringToObject(o, "pd_state", pd_state_name(p.pd_state));
    cJSON_AddStringToObject(o, "confidence", !fresh || !l->model.verified ? "none" :
                            p.pd_state == PD_AMBIGUOUS ? "conservative_floor" : "inferred");
    cJSON_AddBoolToObject(o, "calibrated", l->model.verified);
    cJSON_AddNumberToObject(o, "age_ms", age);
    cJSON_AddBoolToObject(o, "requested_on", p.request.on);
    pd_number(o, "brightness_pct", p.request.brightness_pct);
    pd_number(o, "cct_k", p.request.cct_k);
    cJSON_AddNumberToObject(o, "requested_warm", p.request.warm);
    cJSON_AddNumberToObject(o, "requested_cool", p.request.cool);
    pd_number(o, "safe_mv", l->model.safe_mv);
    pd_number(o, "cap_ma", l->cap_ma);
    cJSON_AddNumberToObject(o, "input_budget_mw", l->input_mw);
    cJSON_AddNumberToObject(o, "led_budget_mw", l->led_mw);
    if (l->model.verified) cJSON_AddNumberToObject(o, "need_mw", l->need_mw);
    else cJSON_AddNullToObject(o, "need_mw");
    cJSON_AddNumberToObject(o, "scale_ppm", l->scale_ppm);
    cJSON_AddNumberToObject(o, "allowed_warm", l->warm);
    cJSON_AddNumberToObject(o, "allowed_cool", l->cool);
    cJSON_AddNumberToObject(o, "commanded_warm", p.warm);
    cJSON_AddNumberToObject(o, "commanded_cool", p.cool);
#ifndef XH_LOAD_BENCH
    cJSON_AddNumberToObject(o, "latch_checks", p.latch_checks);
    pd_number(o, "latch_max_ms", p.latch_max_ms);
    pd_number(o, "min_warm_count", p.min_warm);
    pd_number(o, "min_cool_count", p.min_cool);
    cJSON_AddNumberToObject(o, "peak_total_count", p.peak_total);
    pd_number(o, "sample_offer_mw", fresh ? p.sample_offer_mw : 0);
    pd_number(o, "sample_budget_mw", fresh ? p.sample_budget_mw : 0);
    cJSON_AddNumberToObject(o, "sample_pwm_cap", fresh ? p.sample_pwm_cap : 0);
    cJSON_AddBoolToObject(o, "sample_source_ready", fresh && p.sample_source_ready &&
                          p.state != POWER_BOARD_FAULT);
    const pdm_report_t *d = &p.feedback.pdm;
    cJSON_AddNumberToObject(o, "pdm_density", d->plan.density);
    cJSON_AddStringToObject(o, "pdm_channel", !d->plan.density ? "off" :
                            d->plan.weak_warm ? "warm" : "cool");
    cJSON_AddNumberToObject(o, "pdm_cycles", d->cycles);
    cJSON_AddNumberToObject(o, "pdm_pulses", d->pulses);
    cJSON_AddNumberToObject(o, "pdm_late", d->late);
    cJSON_AddNumberToObject(o, "pdm_mismatches", d->mismatches);
    cJSON_AddNumberToObject(o, "dim_checks", d->pad_checks);
    cJSON_AddNumberToObject(o, "dim_faults", d->pad_faults);
    cJSON_AddNumberToObject(o, "dim_fault_mask", d->fault_mask);
    cJSON_AddNumberToObject(o, "dim_retries", d->sample_retries);
    if (d->pad_faults) {
        cJSON_AddStringToObject(o, "dim_fault_source", d->fault_isr ? "isr" : "task");
        cJSON_AddNumberToObject(o, "dim_fault_first", d->fault_first);
        cJSON_AddNumberToObject(o, "dim_fault_last", d->fault_last);
        cJSON_AddNumberToObject(o, "dim_fault_warm", d->fault_warm);
        cJSON_AddNumberToObject(o, "dim_fault_cool", d->fault_cool);
    }
#endif
    if (l->model.verified || !(p.warm || p.cool))
        cJSON_AddNumberToObject(o, "commanded_mw", p.commanded_mw);
    else cJSON_AddNullToObject(o, "commanded_mw");
    if (fresh) {
        cJSON_AddBoolToObject(o, "en", p.feedback.en);
        cJSON_AddNumberToObject(o, "warm_count", p.feedback.warm);
        cJSON_AddNumberToObject(o, "cool_count", p.feedback.cool);
    } else {
        cJSON_AddNullToObject(o, "en");
        cJSON_AddNullToObject(o, "warm_count");
        cJSON_AddNullToObject(o, "cool_count");
    }
    // Keep synthetic results visibly separate from live power and readback.
    cJSON *test = cJSON_AddObjectToObject(o, "selftest");
    if (test) {
        power_limit_t v;
        cJSON_AddBoolToObject(test, "passed", power_selftest(&v));
        cJSON_AddNumberToObject(test, "led_budget_mw", v.led_mw);
        cJSON_AddNumberToObject(test, "scale_ppm", v.scale_ppm);
        cJSON_AddNumberToObject(test, "warm_count", v.warm);
        cJSON_AddNumberToObject(test, "cool_count", v.cool);
    }
}

#ifdef XH_LOAD_BENCH
static void bench_fields(cJSON *root)
{
    bench_report_t b;
    bench_snapshot(&b);
    cJSON *o = cJSON_AddObjectToObject(root, "bench");
    if (!o) return;
    int64_t now = esp_timer_get_time() / 1000;
    cJSON_AddStringToObject(o, "state", bench_state_name(b.state));
    cJSON_AddStringToObject(o, "mode", bench_mode_name(b.mode));
    cJSON_AddStringToObject(o, "result", b.result ? b.result : "unavailable");
    cJSON_AddBoolToObject(o, "ready", b.ready);
    cJSON_AddBoolToObject(o, "reset_inhibited", b.reset_inhibited);
    cJSON_AddNumberToObject(o, "cancel_keys", b.cancel_keys);
    cJSON_AddNumberToObject(o, "arm_left_ms", b.arm_until > now ? b.arm_until - now : 0);
    cJSON_AddNumberToObject(o, "starts", b.starts);
    cJSON_AddBoolToObject(o, "saw_en", b.saw_en);
    cJSON_AddNumberToObject(o, "en_ms", b.en_ms);
    cJSON_AddNumberToObject(o, "pwm_ms", b.pwm_ms);
    cJSON_AddNumberToObject(o, "seen_warm", b.seen_warm);
    cJSON_AddNumberToObject(o, "seen_cool", b.seen_cool);
    cJSON_AddNumberToObject(o, "peak_total", b.peak_total);
    cJSON_AddNumberToObject(o, "changes", b.changes);
    cJSON_AddBoolToObject(o, "both_seen", b.both_seen);
    cJSON_AddBoolToObject(o, "zero_tail", b.zero_tail);
    pd_number(o, "operator_standby_mv", b.standby_mv);
    cJSON *completed = cJSON_AddArrayToObject(o, "completed");
    for (unsigned i = BENCH_BOOST; i < BENCH_MODE_COUNT; ++i)
        if (b.completed & (1U << i)) cJSON_AddItemToArray(completed, cJSON_CreateString(bench_mode_name(i)));
}

static esp_err_t bench_post(httpd_req_t *r, cJSON *body)
{
    if (!authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    const char *boot = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "boot"));
    const char *mode = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "mode"));
    if (!boot || strcmp(boot, boot_id) || !mode || update_accepted)
        return web_error(r, "409 Conflict", "请重新核对本次启动", "Check the boot ID and try again.");
    bench_command_t cmd = {0};
    for (unsigned i = BENCH_STOP; i < BENCH_MODE_COUNT; ++i)
        if (!strcmp(mode, bench_mode_name(i))) cmd.mode = i;
    if (cmd.mode != BENCH_STOP) {
        double mv = cJSON_GetNumberValue(cJSON_GetObjectItemCaseSensitive(body, "standby_mv"));
        if (!cmd.mode || !(mv >= 19000 && mv <= 21000) || mv != (int)mv)
            return web_error(r, "400 Bad Request", "需要固定试验模式和本次待机实测值",
                "Select a test mode and enter the standby voltage measured for this run.");
        cmd.standby_mv = (uint16_t)mv;
        esp_ota_img_states_t state;
        if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) != ESP_OK ||
            state != ESP_OTA_IMG_VALID)
            return web_error(r, "409 Conflict", "镜像尚未确认",
                "The firmware image has not been confirmed yet.");
    }
    if (!bench_submit(cmd))
        return web_error(r, "409 Conflict", "请检查供电、按键、冷却时间和前置试验",
            "Check the power supply, button state, cooldown time and required prior tests.");
    httpd_resp_set_type(r, "application/json");
    return httpd_resp_sendstr(r, "{\"queued\":true}");
}
#endif

static esp_err_t pd_get(httpd_req_t *r)
{
    if (!authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    pd_report_t report;
    pd_snapshot(&report);
    const pd_status_t *s = &report.status;
    cJSON *o = cJSON_CreateObject();
    if (!o) return web_error(r, "503 Service Unavailable", "内存不足", "The device is out of memory.");
    cJSON_AddStringToObject(o, "boot", boot_id);
    cJSON_AddStringToObject(o, "state", pd_state_name(s->state));
    cJSON_AddStringToObject(o, "error", esp_err_to_name(report.error));
    cJSON_AddNumberToObject(o, "io_errors", report.io_errors);
    cJSON_AddNumberToObject(o, "writes", report.writes);
    pd_number(o, "last_attempt_mv", report.last_attempt_mv);
    pd_number(o, "requested_mv", s->requested_mv);
    pd_number(o, "available_ma", s->available_ma);
    pd_number(o, "inferred_mv", s->inferred_mv);
    pd_number(o, "nominal_floor_mv", s->floor_mv);
    cJSON_AddNullToObject(o, "measured_vbus_mv");
    cJSON_AddNullToObject(o, "rdo_ma");
    power_fields(o);
#ifdef XH_LOAD_BENCH
    bench_fields(o);
#endif
    if (s->raw.address) {
        char hex[2 * PD_CAP_BYTES + 1];
        hex_encode(s->raw.caps, sizeof(s->raw.caps), hex);
        cJSON_AddNumberToObject(o, "age_ms", esp_timer_get_time() / 1000 - s->sampled_ms);
        cJSON_AddNumberToObject(o, "address", s->raw.address);
        cJSON_AddNumberToObject(o, "reg09", s->raw.protocol);
        cJSON_AddNumberToObject(o, "reg50", s->raw.current_50ma);
        cJSON_AddStringToObject(o, "reg60_8f", hex);
    }
    const pd_caps_t *caps = &s->caps;
    pd_number(o, "selected_position", caps->best);
    if (caps->best) {
        pd_pdo_t best = caps->objects[caps->best - 1];
        cJSON_AddNumberToObject(o, "selected_mv", best.mv);
        cJSON_AddBoolToObject(o, "rated_30w", pd_mw(best) >= PD_GOAL_MW);
    }
    if (caps->count) cJSON_AddBoolToObject(o, "outside_spr_guarantee", caps->outside_spr_guarantee);
    cJSON *list = cJSON_AddArrayToObject(o, "objects");
    for (unsigned i = 0; i < caps->count; ++i) {
        pd_pdo_t p = caps->objects[i];
        cJSON *item = cJSON_CreateObject();
        cJSON_AddNumberToObject(item, "position", i + 1);
        cJSON_AddStringToObject(item, "filter", pd_filter_name(p.filter));
        if (p.mv) {
            cJSON_AddNumberToObject(item, "mv", p.mv);
            cJSON_AddNumberToObject(item, "ma", p.ma);
            cJSON_AddNumberToObject(item, "mw", pd_mw(p));
        }
        cJSON_AddItemToArray(list, item);
    }
    return json_reply(r, o);
}

static esp_err_t light_request(httpd_req_t *r, const char *body)
{
    // Recheck after receiving a POST body in case the session was revoked.
    if (!authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    light_patch_t patch;
    if (body && !light_parse(body, r->content_len, &patch))
        return web_error(r, "400 Bad Request", "请检查开关、亮度和色温参数",
            "Check the power, brightness and color temperature settings.");
    light_view_t view;
    if (!power_light_view(body ? &patch : NULL, &view))
#ifndef XH_LOAD_BENCH
        return web_error(r, "409 Conflict", "灯控暂不可用，请检查供电和灯具功率设置，松开按键后重试",
            "Light controls are unavailable. Check the power supply and lamp power "
            "settings, then release the button and try again.");
#else
        return web_error(r, "409 Conflict", "灯控暂不可用或正在试验",
            "Light controls are unavailable or a test is running.");
#endif
    return json_reply(r, light_response(&view, boot_id, esp_timer_get_time() / 1000));
}

static esp_err_t scan_get(httpd_req_t *r)
{
    scan_diag_mark("http-enter", ESP_OK, 0);
    network_status_t net;
    network_status(&net);
#ifdef XH_BLE_CONTROL
    bool claimed = network_admin_set();
    if (!claimed && !network_setup_allowed())
        return web_error(r, "409 Conflict", "当前不能配网", "Wi-Fi setup is unavailable.");
#else
    bool claimed = net.configured;
#endif
    if (claimed && !authorized(r)) {
        scan_diag_mark("http-unauthorized", ESP_FAIL, 0);
        return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    }
    network_ap_t aps[XH_SCAN_LIMIT];
    uint16_t count;
    bool setup_only = false;
#ifdef XH_SCAN_USB
    setup_only = scan_usb_is_loopback(httpd_req_to_sockfd(r));
#endif
    esp_err_t err = network_scan(aps, &count, setup_only);
    scan_diag_sample("http-scan-done", err, count);
    if (err == ESP_ERR_INVALID_STATE)
        return web_error(r, "409 Conflict", "设备正在连接，请稍后重新扫描",
            "The device is connecting. Scan again in a moment.");
    if (err == ESP_ERR_NO_MEM)
        return web_error(r, "503 Service Unavailable", "内存不足", "The device is out of memory.");
    if (err != ESP_OK)
        return web_error(r, "503 Service Unavailable", "扫描失败，请重试", "Wi-Fi scan failed. Please try again.");
    cJSON *list = cJSON_CreateArray();
    for (unsigned i = 0; list && i < count; ++i) {
        cJSON *ap = cJSON_CreateObject();
        if (!ap || !cJSON_AddStringToObject(ap, "ssid", aps[i].ssid) ||
            !cJSON_AddNumberToObject(ap, "rssi", aps[i].rssi) ||
            !cJSON_AddBoolToObject(ap, "locked", aps[i].locked) || !cJSON_AddItemToArray(list, ap)) {
            cJSON_Delete(ap);
            cJSON_Delete(list);
            list = NULL;
        }
    }
#ifdef XH_BLE_CONTROL
    // HTTP returns the original array. GATT management replies are objects.
    if (!r && list) {
        cJSON *obj = cJSON_CreateObject();
        if (!obj || !cJSON_AddItemToObject(obj, "networks", list)) {
            cJSON_Delete(obj);
            cJSON_Delete(list);
            return web_error(NULL, "503 Service Unavailable", "内存不足", "");
        }
        list = obj;
    }
#endif
    scan_diag_sample("http-json-ready", list ? ESP_OK : ESP_ERR_NO_MEM, count);
    err = json_reply(r, list);
    scan_diag_sample("http-reply-done", err, count);
    return err;
}

#ifdef XH_SCAN_AB
static bool scan_ab_setup_socket(httpd_req_t *r)
{
    struct sockaddr_storage addr;
    socklen_t len = sizeof(addr);
    int fd = httpd_req_to_sockfd(r);
    if (fd < 0 || getsockname(fd, (struct sockaddr *)&addr, &len)) return false;
    uint32_t ip = inet_addr("192.168.4.1");
    if (addr.ss_family == AF_INET)
        return ((struct sockaddr_in *)&addr)->sin_addr.s_addr == ip;
#if CONFIG_LWIP_IPV6
    if (addr.ss_family == AF_INET6) {
        struct in6_addr *local = &((struct sockaddr_in6 *)&addr)->sin6_addr;
        return IN6_IS_ADDR_V4MAPPED(local) && !memcmp(&local->s6_addr[12], &ip, 4);
    }
#endif
    return false;
}

static esp_err_t scan_ab_set(httpd_req_t *r, cJSON *body)
{
    network_status_t net;
    network_status(&net);
    if (net.configured || !scan_ab_setup_socket(r))
        return web_error(r, "404 Not Found", "仅限实验配网热点", "Setup AP lab only.");
    if (net.connecting || xh_operation() != XH_NORMAL)
        return web_error(r, "409 Conflict", "设备正忙", "Device is busy.");
    const cJSON *advertising = cJSON_GetObjectItemCaseSensitive(body, "advertising");
    if (!cJSON_IsObject(body) || cJSON_GetArraySize(body) != 1 || !cJSON_IsBool(advertising))
        return web_error(r, "400 Bad Request", "advertising 必须是布尔值", "advertising must be a boolean.");
    bool enabled = cJSON_IsTrue(advertising);
    esp_err_t err = ble_lab_ab_set_advertising(enabled);
    if (err != ESP_OK)
        return web_error(r, "503 Service Unavailable", "未确认 BLE 广播状态，不要开始扫描",
                         "BLE advertising state not confirmed; do not start a scan.");
    httpd_resp_set_type(r, "application/json");
    httpd_resp_set_hdr(r, "Cache-Control", "no-store");
    return httpd_resp_sendstr(r, enabled ? "{\"adv\":true,\"links\":0}" : "{\"adv\":false,\"links\":0}");
}
#endif

static esp_err_t login(httpd_req_t *r, const char *password)
{
    if (esp_timer_get_time() < next_login)
        return web_error(r, "429 Too Many Requests", "请稍后重试",
            "Please try again in a moment.");
    admin_key_t admin;
    uint8_t digest[32];
    if (!password || strlen(password) > 64 || !network_admin(&admin) ||
        !derive_password(password, admin.salt, digest) || mbedtls_ct_memcmp(digest, admin.digest, 32)) {
        next_login = esp_timer_get_time() + 2000000;
        return web_error(r, "401 Unauthorized", "管理密码错误，请重新输入",
            "Incorrect admin password. Please try again.");
    }
    uint8_t random[24];
    esp_fill_random(random, sizeof(random));
    char issued[XH_WEB_SESSION_KEY_LEN + 1];
    hex_encode(random, sizeof(random), issued);
    uint64_t scope;
    portENTER_CRITICAL(&session_lock);
    bool valid = request_scope(r, &scope);
    if (valid) session_issue(&sessions, issued, esp_timer_get_time(), scope);
    portEXIT_CRITICAL(&session_lock);
    if (!valid) return web_error(r, "409 Conflict", "连接失效或正在恢复出厂",
                                 "Connection lost or device resetting to factory settings.");
    cJSON *o = cJSON_CreateObject();
    cJSON_AddStringToObject(o, "token", issued);
    return json_reply(r, o);
}

static esp_err_t configure(httpd_req_t *r, cJSON *body)
{
    xh_config_t config = {0};
    bool configured = network_admin(&config.admin);
    if (configured && !authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    const char *ssid = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "ssid"));
    const char *wifi = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "wifi"));
    const char *admin = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "admin"));
    if (!ssid || !*ssid || strlen(ssid) > 32 || !wifi || strlen(wifi) > 63 ||
        (*wifi && strlen(wifi) < 8))
        return web_error(r, "400 Bad Request", "SSID 应为 1–32 字节，加密网络密码应为 8–63 字节",
            "The SSID must be 1–32 bytes. Secured networks require a password of 8–63 bytes.");
    if (!configured) {
        if (!admin || strlen(admin) < 8 || strlen(admin) > 64)
            return web_error(r, "400 Bad Request", "管理密码应为 8–64 字节",
                "The admin password must be 8–64 bytes.");
        esp_fill_random(config.admin.salt, sizeof(config.admin.salt));
        if (!derive_password(admin, config.admin.salt, config.admin.digest))
            return web_error(r, "500 Internal Server Error", "无法设置管理密码", "Could not set the admin password.");
    }
    strlcpy(config.ssid, ssid, sizeof(config.ssid));
    strlcpy(config.password, wifi, sizeof(config.password));
    if (!network_submit(&config, configured))
        return web_error(r, "409 Conflict", "已有连接请求正在处理",
            "A connection request is already in progress.");
    if (!r) return json_reply(NULL, cJSON_CreateObject());
    return httpd_resp_sendstr(r, "{}");
}

#ifndef XH_LOAD_BENCH
static esp_err_t homekit_request(httpd_req_t *r, cJSON *body)
{
    if (!authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    if (!body) return json_reply(r, homekit_status());
    if (!cJSON_IsObject(body))
        return web_error(r, "400 Bad Request", "请确认 HomeKit 操作",
            "Check the requested HomeKit action.");
    cJSON *enable = cJSON_GetObjectItemCaseSensitive(body, "enabled");
    cJSON *reset = cJSON_GetObjectItemCaseSensitive(body, "unpair");
    cJSON *confirm = cJSON_GetObjectItemCaseSensitive(body, "confirm");
    cJSON *language = cJSON_GetObjectItemCaseSensitive(body, "language");
    bool restart = false;
    if (cJSON_IsBool(enable) && cJSON_GetArraySize(body) == 1) {
        if (homekit_enable(cJSON_IsTrue(enable))) return json_reply(r, homekit_status());
    } else if (language && cJSON_GetArraySize(body) == 1) {
        const char *value = cJSON_GetStringValue(language);
        if (!value || (strcmp(value, "zh") && strcmp(value, "en")))
            return web_error(r, "400 Bad Request", "语言仅支持 zh 或 en", "Use zh or en for the language.");
        const char *name = !strcmp(value, "en") ? XH_NAME_EN : XH_NAME;
        if (!strcmp(xh_name(), name)) return json_reply(r, homekit_status());
        restart = homekit_set_language(value);
    } else if (cJSON_IsTrue(reset) && cJSON_IsTrue(confirm) && cJSON_GetArraySize(body) == 2) {
        restart = homekit_unpair();
    } else return web_error(r, "400 Bad Request", "请确认 HomeKit 操作", "Check the requested HomeKit action.");
    if (restart) {
#ifdef XH_BLE_CONTROL
        if (!r) {
            management->reply = strdup("{\"restarting\":true}");
            management->code = 200;
            atomic_store(&management->done, true);
        } else
#endif
        {
            httpd_resp_set_type(r, "application/json");
            httpd_resp_sendstr(r, "{\"restarting\":true}");
        }
        vTaskDelay(pdMS_TO_TICKS(700));
        esp_restart();
    }
    return web_error(r, "409 Conflict", "无法更新 HomeKit，请检查设备状态",
        "Could not update HomeKit. Check the device status.");
}

static esp_err_t lamp_power_post(httpd_req_t *r, cJSON *body)
{
    // Older clients only send the two power fields. Never reset their limits.
    const cJSON *lo = cJSON_GetObjectItemCaseSensitive(body, "min_pct");
    const cJSON *hi = cJSON_GetObjectItemCaseSensitive(body, "max_pct");
    if (!cJSON_IsObject(body) || cJSON_GetArraySize(body) != (lo || hi ? 4 : 2))
        return web_error(r, "400 Bad Request", "请填写完整的功率和亮度范围",
            "Enter all power settings and both brightness limits.");
    double full = cJSON_GetNumberValue(cJSON_GetObjectItemCaseSensitive(body, "full_mw"));
    double idle = cJSON_GetNumberValue(cJSON_GetObjectItemCaseSensitive(body, "idle_mw"));
    if (!(full >= 0 && full <= LAMP_INPUT_MAX_MW && idle >= 0 && idle <= full) ||
        full != (uint32_t)full || idle != (uint32_t)idle)
        return web_error(r, "400 Bad Request", "请输入有效的满亮功率和待机功率",
            "Enter valid power values for full brightness and standby.");
    lamp_input_t old = settings_lamp_input();
    lamp_input_t input = old;
    input.full_mw = (uint32_t)full;
    input.idle_mw = (uint32_t)idle;
    if (lo || hi) {
        double min_pct = cJSON_GetNumberValue(lo), max_pct = cJSON_GetNumberValue(hi);
        if (!(min_pct >= 1 && min_pct < max_pct && max_pct <= 100) ||
            min_pct != (uint8_t)min_pct || max_pct != (uint8_t)max_pct)
            return web_error(r, "400 Bad Request", "亮度须为 1–100 的整数，最低亮度须小于最高亮度",
                "Use whole numbers from 1 to 100. Minimum brightness must be below maximum brightness.");
        input.min_pct = (uint8_t)min_pct;
        input.max_pct = (uint8_t)max_pct;
    }
    if (!lamp_input_valid(input))
        return web_error(r, "400 Bad Request", "待机功率须小于满亮功率",
            "Standby power must be lower than power at full brightness.");
    if (input.full_mw != old.full_mw || input.idle_mw != old.idle_mw ||
        input.min_pct != old.min_pct || input.max_pct != old.max_pct) {
        if (!light_set_power(false) || power_wait_idle(0) != ESP_OK)
            return web_error(r, "409 Conflict", "灯还未完全关闭，请待输出归零后再保存",
                "Wait until the light is fully off before saving.");
        esp_err_t err = settings_set_lamp_input(input);
        if (err == ESP_ERR_INVALID_STATE)
            return web_error(r, "409 Conflict", "设备正在恢复出厂或更新",
                "A factory reset or update is in progress.");
        if (err != ESP_OK)
            return web_error(r, "500 Internal Server Error", "灯具设置保存失败",
                "Could not save the lamp settings.");
    }
    return json_reply(r, lamp_power_json(input));
}
#endif

#ifdef XH_BLE_CONTROL
static esp_err_t ble_client_name_post(const cJSON *body)
{
    const char *peer_id = request_peer_id();
    if (!peer_id) return web_error(NULL, "403 Forbidden", "请通过已绑定的蓝牙连接上报名称", "");
    const char *name = ble_client_name(body);
    if (!name) return web_error(NULL, "400 Bad Request", "请检查蓝牙客户端名称", "");
    esp_err_t err = xh_ble_set_peer_label(peer_id, false, name);
    if (err == ESP_ERR_INVALID_STATE || err == ESP_ERR_NOT_FOUND)
        return web_error(NULL, "409 Conflict", "当前蓝牙绑定不可用", "");
    if (err != ESP_OK) return web_error(NULL, "503 Service Unavailable", "未能保存蓝牙客户端名称", "");
    cJSON *reply = cJSON_CreateObject();
    if (reply && !cJSON_AddBoolToObject(reply, "saved", true)) {
        cJSON_Delete(reply);
        reply = NULL;
    }
    return json_reply(NULL, reply);
}

static esp_err_t ble_request(httpd_req_t *r, const cJSON *body)
{
    if (!authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    if (xh_operation() != XH_NORMAL)
        return web_error(r, "409 Conflict", "设备正忙，请稍后重试", "The device is busy. Try again later.");
    if (body) {
        const char *id = NULL, *note = NULL;
        xh_ble_action_t action = ble_action(body, &id, &note);
        esp_err_t err = ESP_OK;
        if ((action == XH_BLE_CLEAR || action == XH_BLE_REMOVE) && (!r || !network_lan_enabled()))
            return web_error(r, "409 Conflict", "请通过已启用的局域网解除配对", "Remove pairings via LAN.");
        if (action == XH_BLE_START) {
            if (power_wait_idle(0) != ESP_OK)
                return web_error(r, "409 Conflict", "请先关灯再启动配对", "Turn the light off before pairing.");
            if (!network_pair_start_ble())
                return web_error(r, "409 Conflict", "无法启动配对，请检查绑定名额和设备状态",
                                 "Cannot start pairing. Check bond capacity and device status.");
        } else if (action == XH_BLE_STOP) {
            network_pair_cancel();
        } else if (action == XH_BLE_CLEAR) err = xh_ble_clear();
        else if (action == XH_BLE_REMOVE) err = xh_ble_remove(id);
        else if (action == XH_BLE_NOTE) err = xh_ble_set_peer_label(id, true, note);
        else err = ESP_ERR_INVALID_ARG;
        if (err == ESP_ERR_INVALID_ARG)
            return web_error(r, "400 Bad Request", "请确认蓝牙配对操作", "Check the Bluetooth pairing request.");
        if (err == ESP_ERR_NOT_FOUND)
            return web_error(r, "404 Not Found", "未找到已配对设备，请刷新列表", "Pairing not found. Refresh the list.");
        if (err == ESP_ERR_INVALID_STATE)
            return web_error(r, "409 Conflict", "当前无法更改配对，请检查蓝牙状态",
                             "Cannot change pairings now. Check Bluetooth status.");
        if (err != ESP_OK)
            return web_error(r, "503 Service Unavailable", "未确认配对操作结果，请重新查看蓝牙状态",
                             "Could not confirm the pairing change. Check Bluetooth status.");
    }
    xh_ble_status_t s = {0};
    xh_ble_status(&s);
    xh_pair_state_t state = network_pair_state();
    int64_t left = network_pair_deadline() - esp_timer_get_time();
    char ble_name[XH_BLE_NAME_MAX + 1];
    xh_ble_name(ble_name);
    cJSON *o = cJSON_CreateObject();
    if (!o || !cJSON_AddBoolToObject(o, "available", s.available) ||
        !cJSON_AddStringToObject(o, "name", ble_name) ||
        !cJSON_AddNumberToObject(o, "connections", s.connections) ||
        !cJSON_AddNumberToObject(o, "bonds", s.bonds) ||
        !cJSON_AddNumberToObject(o, "stack_free", s.stack_free) ||
        !cJSON_AddBoolToObject(o, "physical_pairing", true) ||
        !cJSON_AddBoolToObject(o, "remote_pairing", true) ||
        !cJSON_AddBoolToObject(o, "peer_labels", true) ||
        !cJSON_AddBoolToObject(o, "ble_enabled", network_ble_enabled()) ||
        !cJSON_AddBoolToObject(o, "pair_ap", network_pair_ap()) ||
        !cJSON_AddBoolToObject(o, "pairing_slot", true) ||
        !cJSON_AddBoolToObject(o, "local_bond_clear", true) ||
        !cJSON_AddBoolToObject(o, "incomplete_bonds", s.incomplete_bonds) ||
        !cJSON_AddBoolToObject(o, "securing", network_pair_granted()) ||
        !cJSON_AddBoolToObject(o, "pair_mode", state != XH_PAIR_IDLE) ||
        !cJSON_AddBoolToObject(o, "pending", state == XH_PAIR_PENDING) ||
        !cJSON_AddNumberToObject(o, "remaining_s", left > 0 ? (left + 999999) / 1000000 : 0)) {
        cJSON_Delete(o);
        return json_reply(r, NULL);
    }
    cJSON *devices = cJSON_AddArrayToObject(o, "devices");
    if (!devices) {
        cJSON_Delete(o);
        return json_reply(r, NULL);
    }
    for (unsigned i = 0; i < s.peer_count; i++) {
        char name[XH_DEVICE_NAME_MAX + 1] = {0}, note[XH_DEVICE_NAME_MAX + 1] = {0};
        esp_err_t err = xh_ble_peer_labels(s.peers[i].id, name, note);
        // A broken label must not prevent an administrator from unpairing
        // this client or managing the other, unaffected identities.
        cJSON *peer = cJSON_CreateObject();
        if (!peer || !cJSON_AddStringToObject(peer, "id", s.peers[i].id) ||
            (err != ESP_OK && !cJSON_AddBoolToObject(peer, "labels_error", true)) ||
            !cJSON_AddStringToObject(peer, "name", name) ||
            !cJSON_AddStringToObject(peer, "note", note) ||
            !cJSON_AddBoolToObject(peer, "connected", s.peers[i].connected) ||
            !cJSON_AddItemToArray(devices, peer)) {
            cJSON_Delete(peer);
            cJSON_Delete(o);
            return json_reply(r, NULL);
        }
    }
    return json_reply(r, o);
}
#endif

static esp_err_t maintenance_get(httpd_req_t *r)
{
    if (!authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    maintenance_ap_t ap;
    if (!network_maintenance_ap(&ap))
        return web_error(r, "409 Conflict", "请先完成配网",
            "Complete Wi-Fi setup first.");
    cJSON *o = cJSON_CreateObject();
    cJSON_AddStringToObject(o, "ssid", ap.ssid);
    cJSON_AddStringToObject(o, "password", ap.password);
    cJSON_AddStringToObject(o, "ip", "192.168.4.1");
    return json_reply(r, o);
}

#ifdef XH_BLE_CONTROL
static esp_err_t manage(httpd_req_t *r, cJSON *body)
{
    if (!cJSON_IsObject(body) || cJSON_GetArraySize(body) != 1)
        return web_error(r, "400 Bad Request", "一次只能更改一项设置", "Change only one setting at a time.");
    const cJSON *value = body->child;
    // New owners must already hold an authenticated, bonded BLE link.
    // An HTTP request can only create an admin during unclaimed Wi-Fi setup.
    if (!r && !network_admin_set() && !strcmp(value->string, "admin")) {
        const char *password = cJSON_GetStringValue(value);
        if (!password || strlen(password) < 8 || strlen(password) > 64)
            return web_error(r, "400 Bad Request", "管理密码应为 8–64 字节", "Use 8–64 bytes for the admin password.");
        admin_key_t key;
        esp_fill_random(key.salt, sizeof(key.salt));
        if (!derive_password(password, key.salt, key.digest) || !network_set_admin(&key))
            return web_error(r, "409 Conflict", "未能创建管理员，请重新查看设备状态", "Could not create administrator.");
        return status_get(r);
    }
    if (!authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    if (!strcmp(value->string, "device_name")) {
        esp_err_t err = network_set_device_name(cJSON_GetStringValue(value));
        if (err == ESP_ERR_INVALID_ARG)
            return web_error(r, "400 Bad Request", "设备名称需为 1–48 字节，不能全为空白或包含控制字符",
                             "Use 1–48 UTF-8 bytes, with a non-space character and no control characters.");
        if (err == ESP_ERR_INVALID_STATE)
            return web_error(r, "409 Conflict", "设备忙，请稍后重试", "The device is busy. Try again later.");
        if (err != ESP_OK)
            return web_error(r, "503 Service Unavailable", "无法确认设备名称已保存，请重试",
                             "Could not confirm the device name was saved. Try again.");
        return status_get(r);
    }
    if (!cJSON_IsBool(value))
        return web_error(r, "400 Bad Request", "需要布尔值", "Expected a boolean.");
    bool enable = cJSON_IsTrue(value), ok = false;
    if (!strcmp(value->string, "developer")) {
        if (enable && power_wait_idle(0) != ESP_OK)
            return web_error(r, "409 Conflict", "请先关灯", "Turn the lamp off first.");
        ok = network_developer_request(enable);
    } else if (!strcmp(value->string, "ble_enabled")) {
        ok = r && network_set_ble(enable);
    } else if (!strcmp(value->string, "lan_enabled")) {
        ok = network_set_lan(enable);
    } else return web_error(r, "400 Bad Request", "未知设置", "Unknown setting.");
    if (!ok)
        return web_error(r, "409 Conflict", "请确认另一条管理连接可用，设备空闲后重试",
                         "Check the other management connection and retry when idle.");
    return status_get(r);
}
#endif

#ifdef XH_BLE_CONTROL
// Run management on HTTPD's existing task. The BLE host never blocks on
// password derivation, flash, Wi-Fi or a synchronous NimBLE command.
// This is an explicit allowlist, independent of HTTP routing and headers.
static void run_management(void *opaque)
{
    xh_management_t *job = opaque;
    if (!management_attached(job)) {
        management_release(job);
        return;
    }
    management = job;
    cJSON *msg = NULL;
    if (bounded_json(job->request, job->total))
        msg = cJSON_ParseWithOpts(job->request, NULL, true);
    const char *endpoint = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(msg, "endpoint"));
    cJSON *body = cJSON_GetObjectItemCaseSensitive(msg, "body");
    management_token = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(msg, "token"));
    if (!endpoint || (body && !cJSON_IsObject(body)))
        web_error(NULL, "400 Bad Request", "无效的请求", "");
    else if (!network_ble_enabled() || xh_operation() == XH_RESETTING || xh_operation() == XH_UPDATING ||
             (body && xh_operation() != XH_NORMAL))
        web_error(NULL, "409 Conflict", "设备忙，请稍后重试", "");
    else if (!body && !strcmp(endpoint, "status")) status_get(NULL);
    else if (body && !strcmp(endpoint, "client-name")) ble_client_name_post(body);
    else if (body && !strcmp(endpoint, "login"))
        login(NULL, cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "password")));
    else if (body && !strcmp(endpoint, "manage")) manage(NULL, body);
    else if (!authorized(NULL)) web_error(NULL, "401 Unauthorized", "请先登录管理员", "");
    else if (body && !strcmp(endpoint, "logout")) {
        if (revoke_session(NULL)) json_reply(NULL, cJSON_CreateObject());
        else web_error(NULL, "401 Unauthorized", "请重新登录", "");
    } else if (body && !strcmp(endpoint, "setup")) configure(NULL, body);
    else if (body && !strcmp(endpoint, "lamp-power")) lamp_power_post(NULL, body);
    else if (!body && !strcmp(endpoint, "light")) light_request(NULL, NULL);
    else if (!body && !strcmp(endpoint, "pd")) pd_get(NULL);
    else if (!body && !strcmp(endpoint, "scan")) {
        if (!network_lan_enabled() && !network_pair_ap()) web_error(NULL, "409 Conflict", "请先启用局域网", "");
        else scan_get(NULL);
    }
    else if (!body && !strcmp(endpoint, "maintenance")) maintenance_get(NULL);
    else if (!strcmp(endpoint, "homekit")) homekit_request(NULL, body);
    else if (!strcmp(endpoint, "ble")) ble_request(NULL, body);
    else web_error(NULL, "404 Not Found", "不支持的管理请求", "");
    if (!job->code) job->code = 503;
    cJSON_Delete(msg);
    management = NULL;
    management_token = NULL;
    atomic_store(&job->done, true);
    management_release(job);
}

bool web_manage_async(xh_management_t *job)
{
    atomic_fetch_add(&job->refs, 1);
    if (httpd_queue_work(web_server, run_management, job) == ESP_OK) return true;
    management_release(job);
    return false;
}
#endif

// Keep the JSON body buffer off the OTA upload call stack.
static __attribute__((noinline)) esp_err_t post_body(httpd_req_t *r, bool light)
{
    char buf[1024];
    // Returning ESP_FAIL here resets TCP with unread data and can discard
    // the 413 response. Use the same bounded drain as other HTTP errors.
    if (light && r->content_len > LIGHT_BODY_MAX)
        return web_error(r, "413 Content Too Large", "灯光请求过长", "The light control request is too large.");
    if (!r->content_len || r->content_len >= sizeof(buf))
        return web_error(r, "400 Bad Request", "请求长度无效", "Invalid request length.");
    size_t off = 0;
    while (off < r->content_len) {
        int n = httpd_req_recv(r, buf + off, r->content_len - off);
        if (n <= 0) return web_error(r, "408 Request Timeout", "请求中断", "Request interrupted.");
        off += n;
    }
    buf[off] = 0;
    if (light) return light_request(r, buf);
#ifdef XH_BLE_CONTROL
    if (!bounded_json(buf, off))
        return web_error(r, "400 Bad Request", "请求内容无效", "Invalid request body.");
    // ble_action checks field count and scalar types after parsing. Brackets
    // inside a quoted client note are ordinary text.
#endif
    cJSON *body = cJSON_ParseWithOpts(buf, NULL, true);
    if (!body) return web_error(r, "400 Bad Request", "请求内容无效", "Invalid request body.");
    esp_err_t result;
    if (!strcmp(r->uri, "/api/login"))
        result = login(r, cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "password")));
    else if (!strcmp(r->uri, "/api/setup")) result = configure(r, body);
#ifdef XH_BLE_CONTROL
    else if (!strcmp(r->uri, "/api/ble")) result = ble_request(r, body);
    else if (!strcmp(r->uri, "/api/manage")) result = manage(r, body);
#endif
#ifdef XH_SCAN_AB
    else if (!strcmp(r->uri, "/api/scan-diag/ble")) result = scan_ab_set(r, body);
#endif
#ifndef XH_LOAD_BENCH
    else if (!strcmp(r->uri, "/api/homekit")) result = homekit_request(r, body);
    else if (!strcmp(r->uri, "/api/lamp-power")) result = lamp_power_post(r, body);
#else
    else if (!strcmp(r->uri, "/api/bench")) result = bench_post(r, body);
#endif
    else result = web_error(r, "404 Not Found", "未知接口", "Unknown API endpoint.");
    cJSON_Delete(body);
    return result;
}

static esp_err_t post(httpd_req_t *r)
{
#ifdef XH_BLE_CONTROL
    if (!network_lan_enabled() && !network_pair_ap()) return web_error(r, "403 Forbidden", "LAN 已关闭", "LAN disabled.");
    if (!strcmp(r->uri, "/api/manage") && !authorized(r))
        return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
#endif
    xh_operation_t operation = xh_operation();
    if (operation == XH_UPDATING || operation == XH_RESETTING)
        return web_error(r, "409 Conflict", "正在恢复出厂或更新固件",
            "A factory reset or firmware update is in progress.");
    bool light = !strcmp(r->uri, "/api/light");
    if (light && !authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
#ifdef XH_BLE_CONTROL
    if (!strcmp(r->uri, "/api/ble") && !authorized(r))
        return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
#endif
#ifndef XH_LOAD_BENCH
    bool lamp_power = !strcmp(r->uri, "/api/lamp-power");
    if (lamp_power && !authorized(r)) return web_error(r, "401 Unauthorized", "请登录", "Please sign in.");
    if (lamp_power && operation == XH_SWITCHING)
        return web_error(r, "409 Conflict", "正在换网",
            "The device is switching Wi-Fi networks.");
#endif
    // Custom header requires a same-origin request from browsers (no CORS opt-in).
    char header[8];
    if (httpd_req_get_hdr_value_str(r, "X-XH-Request", header, sizeof(header)) != ESP_OK ||
        strcmp(header, "1")) return web_error(r, "403 Forbidden", "请求来源无效", "Invalid request origin.");
    if (!strcmp(r->uri, "/api/logout")) {
        if (!revoke_session(r))
            return web_error(r, "401 Unauthorized", "请重新登录", "Please sign in again.");
        return httpd_resp_sendstr(r, "{}");
    }
    if (!strcmp(r->uri, "/api/ota")) {
        if (!authorized(r)) return web_error(r, "401 Unauthorized", "请重新登录", "Please sign in again.");
        if (operation == XH_SWITCHING)
            return web_error(r, "409 Conflict", "正在换网",
                "The device is switching Wi-Fi networks.");
#ifdef XH_LOAD_BENCH
        bench_report_t b;
        bench_snapshot(&b);
        if (b.state != BENCH_IDLE && b.state != BENCH_FAULT)
            return web_error(r, "409 Conflict", "请先停止试验", "Stop the test first.");
        bench_submit((bench_command_t){.mode = BENCH_STOP});
        esp_err_t err = ota_upload(r);
        if (err == ESP_OK) update_accepted = true;
        return err;
#else
        return ota_upload(r);
#endif
    }
    return post_body(r, light);
}

static esp_err_t get(httpd_req_t *r)
{
#ifdef XH_BLE_CONTROL
    if (!network_lan_enabled() && !network_pair_ap()) return web_error(r, "403 Forbidden", "LAN 已关闭", "LAN disabled.");
#endif
    if (xh_operation() == XH_RESETTING)
        return web_error(r, "503 Service Unavailable", "正在恢复出厂",
            "The device is resetting to factory settings.");
    if (!strcmp(r->uri, "/api/status")) return status_get(r);
#ifdef XH_BLE_CONTROL
    if (!strcmp(r->uri, "/api/ble")) return ble_request(r, NULL);
#endif
#ifndef XH_LOAD_BENCH
    if (!strcmp(r->uri, "/api/homekit")) return homekit_request(r, NULL);
#endif
    if (!strcmp(r->uri, "/api/maintenance")) return maintenance_get(r);
    if (!strcmp(r->uri, "/api/light")) return light_request(r, NULL);
    if (!strcmp(r->uri, "/api/pd")) return pd_get(r);
    if (!strcmp(r->uri, "/api/scan")) return scan_get(r);
    for (size_t i = 0; i < sizeof(web_assets)/sizeof(web_assets[0]); ++i) {
        const web_asset_t *asset = &web_assets[i];
        if (strcmp(asset->uri, r->uri)) continue;
        httpd_resp_set_type(r, asset->type);
        httpd_resp_set_hdr(r, "Content-Encoding", "gzip");
        httpd_resp_set_hdr(r, "Cache-Control", "no-cache");
        httpd_resp_set_hdr(r, "X-Frame-Options", "DENY");
        return httpd_resp_send(r, (const char *)asset->data, asset->size);
    }
    return web_error(r, "404 Not Found", "未找到页面", "Page not found.");
}

void web_start(void)
{
    ESP_ERROR_CHECK(psa_crypto_init() == PSA_SUCCESS ? ESP_OK : ESP_FAIL);
    uint8_t random[8];
    esp_fill_random(random, sizeof(random));
    hex_encode(random, sizeof(random), boot_id);
    httpd_config_t config = HTTPD_DEFAULT_CONFIG();
    config.stack_size = 10240;
#ifndef XH_LOAD_BENCH
    config.max_open_sockets = 5;
#endif
    config.max_req_hdr_len = 2048;
    config.lru_purge_enable = true;
    config.uri_match_fn = httpd_uri_match_wildcard;
    httpd_handle_t server;
    ESP_ERROR_CHECK(httpd_start(&server, &config));
#ifdef XH_BLE_CONTROL
    web_server = server;
#endif
    const httpd_uri_t routes[] = {
        {.uri = "/api/*", .method = HTTP_POST, .handler = post},
        {.uri = "/*", .method = HTTP_GET, .handler = get}
    };
    for (size_t i = 0; i < sizeof(routes)/sizeof(routes[0]); i++)
        ESP_ERROR_CHECK(httpd_register_uri_handler(server, &routes[i]));
    ESP_LOGI("xh_web", "Console ready at http://%s/", xh_local_address());
}

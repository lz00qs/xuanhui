#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "hub.h"
#include "cJSON.h"
#include "esp_app_desc.h"
#include "esp_ota_ops.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "mbedtls/constant_time.h"
#include "psa/crypto.h"
#include "web_assets.h"

static char session_key[49], boot_id[17];
static int64_t expires_at, next_login;
esp_err_t web_error(httpd_req_t *r, const char *code, const char *msg)
{
    httpd_resp_set_status(r, code);
    httpd_resp_set_type(r, "text/plain; charset=utf-8");
    esp_err_t sent = httpd_resp_sendstr(r, msg);
    // Let HTTPD drain bounded request bodies before reusing the connection.
    return r->content_len > 2 * 1024 * 1024 ? ESP_FAIL : sent;
}

static bool authorized(httpd_req_t *r)
{
    char token[sizeof(session_key)];
    return expires_at > esp_timer_get_time() &&
        httpd_req_get_hdr_value_str(r, "X-Hub-Session", token, sizeof(token)) == ESP_OK &&
        strlen(token) == sizeof(token)-1 && !mbedtls_ct_memcmp(token, session_key, sizeof(token));
}

static esp_err_t json_reply(httpd_req_t *r, cJSON *object)
{
    char *json = object ? cJSON_PrintUnformatted(object) : NULL;
    cJSON_Delete(object);
    if (!json) return web_error(r, "503 Service Unavailable", "内存不足");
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

static esp_err_t status_get(httpd_req_t *r)
{
    network_status_t net;
    network_status(&net);
    const esp_partition_t *target = esp_ota_get_next_update_partition(NULL);
    const esp_app_desc_t *app = esp_app_get_description();
    char hash[65];
    hex_encode(app->app_elf_sha256, sizeof(app->app_elf_sha256), hash);
    cJSON *o = cJSON_CreateObject();
    cJSON_AddBoolToObject(o, "configured", net.configured);
    cJSON_AddBoolToObject(o, "authenticated", authorized(r));
    cJSON_AddBoolToObject(o, "connecting", net.connecting);
    cJSON_AddStringToObject(o, "error", net.error);
    cJSON_AddStringToObject(o, "ip", net.ip);
    cJSON_AddStringToObject(o, "ssid", net.ssid);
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

static esp_err_t scan_get(httpd_req_t *r)
{
    network_status_t net;
    network_status(&net);
    if (net.configured && !authorized(r)) return web_error(r, "401 Unauthorized", "请登录");
    if (net.connecting || esp_wifi_scan_start(NULL, true) != ESP_OK)
        return web_error(r, "409 Conflict", "设备正在连接，请稍后重新扫描");
    uint16_t count = 20;
    wifi_ap_record_t *aps = calloc(count, sizeof(*aps));
    if (!aps) {
        esp_wifi_clear_ap_list();
        return web_error(r, "503 Service Unavailable", "内存不足");
    }
    esp_err_t err = esp_wifi_scan_get_ap_records(&count, aps);
    cJSON *list = cJSON_CreateArray();
    for (int i = 0; err == ESP_OK && i < count; i++) {
        if (!aps[i].ssid[0]) continue;
        cJSON *ap = cJSON_CreateObject();
        cJSON_AddStringToObject(ap, "ssid", (char *)aps[i].ssid);
        cJSON_AddNumberToObject(ap, "rssi", aps[i].rssi);
        cJSON_AddBoolToObject(ap, "locked", aps[i].authmode != WIFI_AUTH_OPEN);
        cJSON_AddItemToArray(list, ap);
    }
    free(aps);
    if (err != ESP_OK) {
        cJSON_Delete(list);
        return web_error(r, "503 Service Unavailable", "扫描失败，请重试");
    }
    return json_reply(r, list);
}

static esp_err_t login(httpd_req_t *r, const char *password)
{
    if (esp_timer_get_time() < next_login) return web_error(r, "429 Too Many Requests", "请稍后重试");
    admin_key_t admin;
    uint8_t digest[32];
    if (!password || strlen(password) > 64 || !network_admin(&admin) ||
        !derive_password(password, admin.salt, digest) || mbedtls_ct_memcmp(digest, admin.digest, 32)) {
        next_login = esp_timer_get_time() + 2000000;
        return web_error(r, "401 Unauthorized", "管理密码错误，请重新输入");
    }
    uint8_t random[24];
    esp_fill_random(random, sizeof(random));
    hex_encode(random, sizeof(random), session_key);
    expires_at = esp_timer_get_time() + 3600000000LL;
    cJSON *o = cJSON_CreateObject();
    cJSON_AddStringToObject(o, "token", session_key);
    return json_reply(r, o);
}

static esp_err_t configure(httpd_req_t *r, cJSON *body)
{
    hub_config_t config = {0};
    bool configured = network_admin(&config.admin);
    if (configured && !authorized(r)) return web_error(r, "401 Unauthorized", "请登录");
    const char *ssid = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "ssid"));
    const char *wifi = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "wifi"));
    const char *admin = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "admin"));
    if (!ssid || !*ssid || strlen(ssid) > 32 || !wifi || strlen(wifi) > 63 ||
        (*wifi && strlen(wifi) < 8))
        return web_error(r, "400 Bad Request", "SSID 应为 1–32 字节，加密网络密码应为 8–63 字节");
    if (!configured) {
        if (!admin || strlen(admin) < 8 || strlen(admin) > 64)
            return web_error(r, "400 Bad Request", "管理密码应为 8–64 字节");
        esp_fill_random(config.admin.salt, sizeof(config.admin.salt));
        if (!derive_password(admin, config.admin.salt, config.admin.digest))
            return web_error(r, "500 Internal Server Error", "无法设置管理密码");
    }
    strlcpy(config.ssid, ssid, sizeof(config.ssid));
    strlcpy(config.password, wifi, sizeof(config.password));
    if (!network_submit(&config, configured)) return web_error(r, "409 Conflict", "已有连接请求正在处理");
    return httpd_resp_sendstr(r, "{}");
}

static esp_err_t post(httpd_req_t *r)
{
    // Custom header requires a same-origin request from browsers (no CORS opt-in).
    char header[8];
    if (httpd_req_get_hdr_value_str(r, "X-Hub-Request", header, sizeof(header)) != ESP_OK ||
        strcmp(header, "1")) return web_error(r, "403 Forbidden", "请求来源无效");
    if (!strcmp(r->uri, "/api/ota") || !strcmp(r->uri, "/api/logout")) {
        if (!authorized(r)) return web_error(r, "401 Unauthorized", "请重新登录");
        if (!strcmp(r->uri, "/api/ota")) return ota_upload(r);
        expires_at = 0;
        return httpd_resp_sendstr(r, "{}");
    }
    char buf[1024];
    if (!r->content_len || r->content_len >= sizeof(buf))
        return web_error(r, "400 Bad Request", "请求长度无效");
    size_t off = 0;
    while (off < r->content_len) {
        int n = httpd_req_recv(r, buf + off, r->content_len - off);
        if (n <= 0) return web_error(r, "408 Request Timeout", "请求中断");
        off += n;
    }
    buf[off] = 0;
    cJSON *body = cJSON_ParseWithOpts(buf, NULL, true);
    if (!body) return web_error(r, "400 Bad Request", "请求内容无效");
    esp_err_t result;
    if (!strcmp(r->uri, "/api/login"))
        result = login(r, cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(body, "password")));
    else if (!strcmp(r->uri, "/api/setup")) result = configure(r, body);
    else result = web_error(r, "404 Not Found", "未知接口");
    cJSON_Delete(body);
    return result;
}

static esp_err_t get(httpd_req_t *r)
{
    if (!strcmp(r->uri, "/api/status")) return status_get(r);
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
    return web_error(r, "404 Not Found", "未找到页面");
}

void web_start(void)
{
    ESP_ERROR_CHECK(psa_crypto_init() == PSA_SUCCESS ? ESP_OK : ESP_FAIL);
    uint8_t random[8];
    esp_fill_random(random, sizeof(random));
    hex_encode(random, sizeof(random), boot_id);
    httpd_config_t config = HTTPD_DEFAULT_CONFIG();
    config.stack_size = 10240;
    config.max_req_hdr_len = 2048;
    config.lru_purge_enable = true;
    config.uri_match_fn = httpd_uri_match_wildcard;
    httpd_handle_t server;
    ESP_ERROR_CHECK(httpd_start(&server, &config));
    const httpd_uri_t routes[] = {
        {.uri = "/api/*", .method = HTTP_POST, .handler = post},
        {.uri = "/*", .method = HTTP_GET, .handler = get}
    };
    for (size_t i = 0; i < sizeof(routes)/sizeof(routes[0]); i++)
        ESP_ERROR_CHECK(httpd_register_uri_handler(server, &routes[i]));
}

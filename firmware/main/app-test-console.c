// UART0 only. Console commands simulate key edges and peripheral signals.
// Authentication, timing, storage and network requests stay in the main firmware.
#include "app-test.h"
#include "board.h"
#include "power.h"
#include "settings.h"
#include "xuanhui-hub.h"
#include "ble-control.h"
#include "driver/uart.h"
#include "esp_app_desc.h"
#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <inttypes.h>
#include <stdio.h>
#include <string.h>

#ifndef CONFIG_ESP_CONSOLE_UART_DEFAULT
#error "App tests require UART0 on the CH340"
#endif
#include "app-test-input.h"

static portMUX_TYPE key_lock = portMUX_INITIALIZER_UNLOCKED;
static unsigned mask;
static int64_t release_at;

static int64_t now_ms(void) { return esp_timer_get_time() / 1000; }

// The power task samples the pulse independently of the console. Losing
// the serial connection can never leave a virtual key pressed.
unsigned board_keys(void)
{
    portENTER_CRITICAL(&key_lock);
    unsigned keys = now_ms() < release_at ? mask : 0;
    portEXIT_CRITICAL(&key_lock);
    return keys;
}

static bool busy(void)
{
    // Only the console writes release_at. Leave an observable all-up gap.
    return now_ms() < release_at + SW1_RELEASE_MS + 50;
}

static const char *press(unsigned key, unsigned duration)
{
    if (busy() || now_ms() < SW1_BOOT_GUARD_MS) return "wait";
    portENTER_CRITICAL(&key_lock);
    mask = key;
    release_at = now_ms() + duration;
    portEXIT_CRITICAL(&key_lock);
    return "pressed";
}

static const char *execute(const char *command)
{
    if (xh_operation() != XH_NORMAL) return "busy";
    xh_pair_state_t pair = network_pair_state();
    bool pending = network_developer_pending();
    bool pairing = pair != XH_PAIR_IDLE || network_pair_granted();
    if (!strcmp(command, "pair")) return pairing ? "busy" : press(BOARD_BOOT, 3600);
    if (!strcmp(command, "accept") || !strcmp(command, "reject")) {
        if (pair != XH_PAIR_PENDING) return "no_request";
        return press(command[0] == 'a' ? WHEEL_MIDDLE : WHEEL_LEFT, 160);
    }
    if (!strcmp(command, "confirm"))
        return pending && !pairing ? press(BOARD_BOOT, 160) : "no_request";
    if (!strcmp(command, "stop"))
        return pending ? "developer_pending" : press(BOARD_BOOT, 160);
    if (!strncmp(command, "key ", 4)) {
        unsigned duration;
        unsigned key = test_wheel(command + 4, &duration);
        if (!key) return "syntax";
        if (pairing && !(pair == XH_PAIR_OPEN && key == WHEEL_RIGHT)) return "busy";
        return press(key, duration);
    }
    if (!strncmp(command, "pd ", 3)) return app_test_select(command + 3) ? "selected" : "syntax";
    if (pairing || pending || busy()) return "busy";
    if (!strcmp(command, "fault")) {
        app_test_fault();
        return "injected";
    }
    power_report_t output;
    power_snapshot(&output);
    if (!strcmp(command, "restart"))
        return output.state == POWER_BOARD_FAULT ? press(BOARD_BOOT, 2000) : "no_fault";
    if (!strncmp(command, "reset ", 6)) {
        if (strlen(command + 6) != 12 || strcmp(command + 6, xh_device_id())) return "wrong_id";
        if (!power_output_off(&output) || output.wheel.intent.on || output.reset.phase != RESET_READY)
            return "not_off";
        return press(BOARD_BOOT, SW1_HINT_END_MS + 300);
    }
    return "syntax";
}

static void status(void)
{
    light_view_t v;
    power_light_view(NULL, &v);
    const power_report_t *p = &v.output;
    lamp_input_t input = settings_lamp_input();
    network_status_t net;
    network_status(&net);
    xh_ble_status_t ble;
    xh_ble_status(&ble);
    const esp_partition_t *running = esp_ota_get_running_partition();
    const esp_partition_t *other = esp_ota_get_next_update_partition(running);
    esp_ota_img_states_t state;
    bool valid = esp_ota_get_state_partition(running, &state) == ESP_OK && state == ESP_OTA_IMG_VALID;
    bool invalid = other && esp_ota_get_state_partition(other, &state) == ESP_OK &&
                   (state == ESP_OTA_IMG_INVALID || state == ESP_OTA_IMG_ABORTED);
    char image[65];
    hex_encode(esp_app_get_description()->app_elf_sha256, 32, image);
    static const char *const names[] = {"idle", "open", "pending"};
    const char *pair = network_pair_granted() ? "securing" : names[network_pair_state()];
    // Fields from users (including SSID, labels and secrets) never reach UART.
    printf("XHT {\"version\":\"%s\",\"id\":\"%s\",\"slot\":\"%s\",\"valid\":%d,"
           "\"image\":\"%s\",\"other_invalid\":%d,\"updating\":%d,"
           "\"ms\":%" PRId64 ",\"busy\":%d,\"pair\":\"%s\",\"bonds\":%u,\"connections\":%u,"
           "\"secure\":%u,\"ble\":%d,\"lan\":%d,\"configured\":%d,\"ip\":\"%s\",\"admin\":%d,"
           "\"developer\":%d,\"confirm\":%d,\"pd\":\"%s\",\"profile\":\"%s\",\"mv\":%u,"
           "\"ma\":%u,\"budget_mw\":%u,\"full_mw\":%u,\"idle_mw\":%u,\"min\":%u,\"max\":%u,"
           "\"ready\":%d,\"on\":%d,\"brightness\":%u,\"cct_k\":%u,\"output\":\"%s\","
           "\"reason\":\"%s\",\"en\":%d,\"warm\":%u,\"cool\":%u,\"pwm_cap\":%u,"
           "\"read_ok\":%d,\"read_warm\":%u,\"read_cool\":%u,"
           "\"applied\":%d,\"heap\":%u,\"stack\":%u}\n",
           esp_app_get_description()->version, xh_device_id(), running->label, valid,
           image, invalid, xh_operation() == XH_UPDATING,
           now_ms(), busy(), pair, ble.bonds, ble.connections, ble.authenticated,
           network_ble_enabled(), network_lan_enabled(), net.configured, net.ip, network_admin_set(),
           xh_developer_enabled(), network_developer_pending(), pd_state_name(v.supply.state),
           app_test_profile(), v.supply.requested_mv, v.supply.available_ma,
           (unsigned)p->sample_budget_mw, (unsigned)input.full_mw, (unsigned)input.idle_mw,
           v.min_pct, v.max_pct, v.web_start_ready, v.target.on, v.target.brightness_pct,
           v.target.cct_k, power_state_name(p->state), power_reason_name(p->limit.reason),
           p->feedback.en, p->warm, p->cool, p->sample_pwm_cap, p->feedback_valid,
           (unsigned)p->feedback.warm, (unsigned)p->feedback.cool, v.applied_version == v.version,
           (unsigned)esp_get_free_heap_size(), (unsigned)uxTaskGetStackHighWaterMark(NULL));
}

static void console_task(void *arg)
{
    test_line_t line = {0};
    bool pending = false, confirm = false;
    for (;;) {
        unsigned char bytes[64];
        int count = uart_read_bytes(UART_NUM_0, bytes, sizeof(bytes), pdMS_TO_TICKS(100));
        for (int i = 0; i < count; ++i) {
            const char *command = test_feed(&line, bytes[i]);
            if (!command) continue;
            if (!strcmp(command, "status")) status();
            else printf("XHT {\"result\":\"%s\"}\n", execute(command));
            fflush(stdout);
        }
        bool request = network_pair_state() == XH_PAIR_PENDING;
        bool developer = network_developer_pending();
        if (request && !pending) puts("XHT! pending: accept / reject");
        if (developer && !confirm) puts("XHT! developer: confirm");
        pending = request;
        confirm = developer;
    }
}

void app_test_console_start(void)
{
    ESP_LOGW("xh_test", "APP TEST ONLY: virtual PD, keys and output. UART0: XHT status");
    ESP_ERROR_CHECK(uart_driver_install(UART_NUM_0, 1024, 0, 0, NULL, 0));
    if (xTaskCreate(console_task, "xh_test", 5120, NULL, 2, NULL) != pdPASS)
        ESP_LOGE("xh_test", "No memory for console");
}

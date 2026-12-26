// Execute the real boot and reset workers with deterministic SW1 samples.
#include <setjmp.h>
#include <stdio.h>
#include <string.h>
#include "ble-control.h"
#include "esp_ota_ops.h"
#include "power.h"
#include "settings.h"
#include "xuanhui-hub.h"

void app_main(void);
static const char *scenario;
static int64_t now;
static unsigned init, loads, erases, network, web, drains, rollbacks;
static unsigned tasks, controls, en_reads;
static void (*worker)(void *);
static jmp_buf stop;
enum { RESTART = 1, ROLLBACK, NO_STORAGE };
static bool test(const char *name) { return !strcmp(scenario, name); }
static bool control_missing(void)
{
    return test("no-buttons") || test("no-settings") || test("no-power") ||
           test("control-rollback") || test("control-no-fallback");
}
static bool failure_after_start(void)
{
    return test("gpio-only") || test("idle-failed") || test("pd-failed");
}

int64_t esp_timer_get_time(void) { return now * 1000; }
void vTaskDelay(unsigned ms)
{
    now += ms;
    assert(now < 70000);
    if (now > 62000 && test("unwritable")) longjmp(stop, NO_STORAGE);
    if (control_missing()) {
        if (now == 20500) assert(xh_claim(XH_SWITCHING));
        if (now == 21500) xh_finish_switch();
        if (now == 24000) {
            assert(xh_claim(XH_UPDATING));
            xh_ota_failed(); // Complete between two key samples.
        }
    }
}
_Noreturn void esp_restart(void) { longjmp(stop, RESTART); }
void capture_log(const char *format, ...) {}
int defer_worker(void (*fn)(void *), void *arg)
{
    ++tasks;
    if ((tasks == 1 && test("no-buttons")) || (tasks == 2 && test("no-settings"))) return 0;
    worker = fn;
    return 1;
}
esp_err_t board_init(void) { return test("gpio") || test("gpio-only") ? ESP_FAIL : ESP_OK; }
esp_err_t board_read_en(bool *high)
{
    assert(control_missing() && web && !erases);
    ++en_reads;
    *high = now == 35700;
    if (now == 32700) return ESP_FAIL;
    assert(now == 35700 || now == 38200);
    return ESP_OK;
}
void board_scan_buttons(int64_t us) { assert(0); }
unsigned board_keys(void)
{
    assert(!test("gpio") && !failure_after_start());
    if (control_missing()) {
        assert(network && web && !erases && !test("control-rollback"));
        assert(rollbacks == (unsigned)test("control-no-fallback"));
        // Held on entry, before boot guard, 10 s, chord, busy switch,
        // intervening OTA and just outside both duration limits.
        if (now == 18000) return BOARD_BOOT | WHEEL_RIGHT;
        return now < 1600 || (now >= 2000 && now < 4000) ||
               (now >= 5000 && now < 15000) || (now >= 17000 && now < 19000) ||
               (now >= 20000 && now < 22000) || (now >= 23000 && now < 25000) ||
               (now >= 26000 && now < 27490) || (now >= 28000 && now < 30510) ||
               // Both inclusive endpoints with EN unreadable or high, then a safe retry.
               (now >= 31000 && now < 32500) || (now >= 33000 && now < 35500) ||
               (now >= 36000 && now < 38000) ? BOARD_BOOT : 0;
    }
    // Already pressed on entry, a pairing gesture, a 9.99 s hold, then
    // a valid 10 s press. Press again briefly while waiting for reboot.
    return now < 13000 || (now >= 13500 && now < 18000) ||
           (now >= 19000 && now < 28990) || (now >= 30000 && now < 40000) ||
           (now >= 41800 && now < 42500) ? BOARD_BOOT : 0;
}

esp_err_t nvs_flash_init(void)
{
    ++init;
    if (test("unwritable") || (test("init") && init <= 3)) return ESP_FAIL;
    return test("transient") && init == 1 ? ESP_FAIL : ESP_OK;
}
esp_err_t settings_open(preference_t *p, pref_source_t *source)
{
    ++loads;
    if (test("transient")) return loads == 1 ? ESP_FAIL : ESP_OK;
    return test("network") || test("runtime") || control_missing() || failure_after_start()
           ? ESP_OK : ESP_ERR_INVALID_STATE;
}
esp_err_t settings_erase(void)
{
    assert(xh_operation() == XH_RESETTING);
    ++erases;
    if (test("runtime") && erases <= 3) return ESP_FAIL;
    assert(now == 41700); // Must wait for release and the full hint interval.
    return ESP_OK;
}
esp_err_t settings_write(preference_t p) { assert(0); }
esp_err_t settings_write_ota(preference_t p) { assert(0); }
void power_snapshot(power_report_t *p) { assert(0); }
bool power_output_off(const power_report_t *p) { assert(0); }
esp_err_t power_start(void) { ++controls; return control_missing() ? ESP_FAIL : ESP_OK; }
esp_err_t power_wait_idle(unsigned gen) { return test("idle-failed") ? ESP_FAIL : ESP_OK; }
esp_err_t pd_start(void) { return test("pd-failed") ? ESP_FAIL : ESP_OK; }
esp_err_t network_start(void) { ++network; return test("network") ? ESP_FAIL : ESP_OK; }
void web_start(void) { ++web; }
void network_forget(void) { ++drains; }
void web_forget_session(void) { ++drains; }
#ifndef XH_LOAD_BENCH
lamp_input_t settings_read_lamp_input(void) { return (lamp_input_t){0}; }
esp_err_t settings_write_lamp_input(lamp_input_t input) { assert(0); }
void homekit_store_drain(void) { ++drains; }
bool homekit_english(void) { return false; }
void homekit_start(void) {}
void xh_set_language(bool en) {}
void xh_ble_start(void) {}
void xh_ble_status(xh_ble_status_t *ble) { assert(0); }
void xh_ble_drain(void) { ++drains; }
#endif
const esp_partition_t *esp_ota_get_running_partition(void) { return NULL; }
esp_err_t esp_ota_get_state_partition(const esp_partition_t *p, esp_ota_img_states_t *state)
{
    bool pending = test("rollback") || test("no-fallback") ||
                   test("control-rollback") || test("control-no-fallback");
    *state = pending ? ESP_OTA_IMG_PENDING_VERIFY : ESP_OTA_IMG_VALID;
    return ESP_OK;
}
esp_err_t esp_ota_mark_app_invalid_rollback_and_reboot(void)
{
    ++rollbacks;
    if (test("rollback") || test("control-rollback")) longjmp(stop, ROLLBACK);
    return ESP_FAIL;
}
esp_err_t esp_ota_mark_app_valid_cancel_rollback(void) { assert(0); }

int main(int argc, char **argv)
{
    assert(argc == 2);
    scenario = argv[1];
    switch (setjmp(stop)) {
    case 0:
        app_main();
        if (test("runtime")) {
            assert(network && web && worker && xh_claim(XH_RESETTING));
            worker(NULL);
            assert(0);
        }
        if (test("transient"))
            assert(init == 2 && loads == 2 && network && web && !erases && xh_operation() == XH_NORMAL);
        else if (failure_after_start())
            assert(network && web && !en_reads && !erases && controls == (unsigned)!test("gpio-only"));
        else assert(test("gpio") && !network && !web && !erases && loads == 3);
        break;
    case ROLLBACK:
        assert(rollbacks == 1 && !erases && !en_reads);
        if (test("control-rollback")) assert(web && network && controls);
        else assert(test("rollback") && !network && !web);
        break;
    case NO_STORAGE:
        // Three attempts at boot and three after the only authorized press.
        assert(init == 6 && !loads && !erases && !network && !web && xh_operation() == XH_RESETTING);
        break;
    case RESTART:
        if (control_missing()) {
            assert(now == 38200 && en_reads == 3 && !erases && !drains && xh_operation() == XH_UPDATING);
            assert(controls == (unsigned)!(test("no-buttons") || test("no-settings")));
            break;
        }
        assert(now == 42700 && xh_operation() == XH_RESETTING);
        assert(rollbacks == (unsigned)test("no-fallback"));
        if (test("runtime")) assert(erases == 4 && drains >= 2);
        else {
            assert(!web && !drains && erases == 1);
            assert(network == (unsigned)test("network"));
            if (test("init")) assert(!loads && init == 4);
            else assert(loads == (test("network") ? 1u : 3u));
        }
        break;
    default:
        assert(0);
    }
    printf("PASS boot/reset path: %s\n", scenario);
}

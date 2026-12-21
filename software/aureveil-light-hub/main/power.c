#include "power.h"
#include "pd.h"
#include "settings.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#ifdef HUB_LOAD_BENCH
#include "bench.h"
#include "esp_system.h"
#include "esp_wifi.h"
#elif defined(HUB_SW2_SAMPLE)
#include "sw2_sample.h"
#include "esp_system.h"
#endif

#ifndef HUB_SW2_SAMPLE
// Order matches pd_voltage_code(). No independent VBUS measurement or
// validated LED/thermal/peak data yet. Zero entries deny physical output.
// See tests/power/README.md before approving a row or a cable limit.
static const power_config_t config = {
    .profiles = {
        {.nominal_mv = 5000}, {.nominal_mv = 9000}, {.nominal_mv = 12000},
        {.nominal_mv = 15000}, {.nominal_mv = 20000},
    },
};
#endif

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static light_target_t desired = LIGHT_DEFAULT_TARGET;
static sw2_t sw2;
static power_report_t latest;
static pd_status_t latest_supply;
static uint64_t version = 1, applied_version;

#ifdef HUB_LOAD_BENCH
static bench_command_t pending;
static bench_report_t test_report;
static bool starting_test;
#endif
#ifdef HUB_8S_OUTPUT
static esp_timer_handle_t guard;

// Secondary software deadline, independent of scheduling the power task.
// A missed stop must reboot into the unarmed state, never auto-retry.
static void guard_expired(void *arg)
{
    esp_restart();
}
#endif

#ifdef HUB_SW2_SAMPLE
// Identify is a short overlay. Never write it into SW2 intent or memory.
static int64_t identify_until;
static bool identify_start;

bool power_identify(void)
{
    int64_t now = esp_timer_get_time() / 1000;
    portENTER_CRITICAL(&lock);
    bool ready = hub_operation() == HUB_NORMAL &&
                 !identify_until && !sw2.raw && !sw2.report.active &&
                 (desired.on ? latest.released && latest.sample_source_ready &&
                               latest.feedback_valid && latest.feedback.en :
                  sw2_sample_web_ready(&latest, &sw2, hub_operation(), now));
    if (ready) {
        identify_start = !desired.on;
        identify_until = now + (desired.on ? 800 : 1200);
    }
    portEXIT_CRITICAL(&lock);
    return ready;
}

// Independent deadline while EN is released. Only the control task feeds it.
enum { SAMPLE_GUARD_US = 350000 };
bool sample_guard_start(void) { return esp_timer_start_once(guard, SAMPLE_GUARD_US) == ESP_OK; }
bool sample_guard_refresh(void) { return esp_timer_restart(guard, SAMPLE_GUARD_US) == ESP_OK; }
bool sample_guard_stop(void) { return esp_timer_stop(guard) == ESP_OK; }

// Only wake the writer. The next iteration still reads back both channels,
// checks EN, PD and keys, and uses the latest target rather than a queued one.
static void latch_wake(void *task)
{
    xTaskNotifyGive((TaskHandle_t)task);
}

// Clamp only the user target. Fades can still reach zero, and a lower PD
// budget can cap the emitted duty without rewriting the user's preference.
static bool clamp_brightness(void)
{
    unsigned pct = desired.brightness_pct;
    if (pct < sw2.min_pct) pct = sw2.min_pct;
    if (pct > sw2.max_pct) pct = sw2.max_pct;
    return pct != desired.brightness_pct && light_change(&desired, LIGHT_BRIGHTNESS, pct);
}

// Called before the task starts or under the target lock. The settings
// accessor only copies its RAM snapshot and never calls back into power.
static lamp_input_t lamp_snapshot(void)
{
    lamp_input_t input = lamp_input_defaults(settings_lamp_input());
    if (sw2.min_pct != input.min_pct || sw2.max_pct != input.max_pct) {
        sw2_cancel(&sw2);
        sw2.min_pct = input.min_pct;
        sw2.max_pct = input.max_pct;
    }
    return input;
}
#endif

#ifdef HUB_LOAD_BENCH

bool bench_guard_start(unsigned ms)
{
    return esp_timer_start_once(guard, (uint64_t)ms * 1000) == ESP_OK;
}

bool bench_guard_stop(void)
{
    return esp_timer_stop(guard) == ESP_OK;
}

void bench_snapshot(bench_report_t *report)
{
    portENTER_CRITICAL(&lock);
    *report = test_report;
    if (pending.mode) report->ready = false;
    portEXIT_CRITICAL(&lock);
}

bool bench_submit(bench_command_t cmd)
{
    cmd.issued_ms = esp_timer_get_time() / 1000;
    portENTER_CRITICAL(&lock);
    bool accept = cmd.mode == BENCH_STOP ||
                  (hub_operation() == HUB_NORMAL && latest.reset.phase == RESET_READY &&
                   !pending.mode && !starting_test && bench_allowed(&test_report, cmd));
    if (accept) pending = cmd;
    portEXIT_CRITICAL(&lock);
    return accept;
}

static void disconnect_stop(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    // Offline controls must keep working. Cancel only an actual fixture run
    // (including the tick between dequeuing an arm command and publication).
    portENTER_CRITICAL(&lock);
    if (pending.mode || starting_test || test_report.state != BENCH_IDLE)
        pending = (bench_command_t){.mode = BENCH_STOP};
    portEXIT_CRITICAL(&lock);
}
#endif

static bool writable(void)
{
#ifdef HUB_LOAD_BENCH
    if (pending.mode || starting_test || test_report.state != BENCH_IDLE) return false;
#endif
    hub_operation_t operation = hub_operation();
    return operation == HUB_NORMAL || operation == HUB_SWITCHING;
}

// One overwriteable target, not a FIFO of slider events. Merge with the
// current SW2 intent under the same lock. No allocation, I/O or JSON here.
bool power_light_view(const light_patch_t *patch, light_view_t *out)
{
    portENTER_CRITICAL(&lock);
#ifdef HUB_SW2_SAMPLE
    // A read or write can arrive immediately after saving, before the next tick.
    lamp_snapshot();
    if (clamp_brightness()) ++version;
    bool ready = !desired.on && sw2_sample_web_ready(&latest, &sw2, hub_operation(),
                                                     esp_timer_get_time() / 1000);
#endif
    if (patch) {
        light_target_t before = desired;
#ifdef HUB_SW2_SAMPLE
        // Only an OFF -> ON edge requires admission. An explicit OFF must
        // still be able to cancel a pending start or a PD recovery.
        if (patch->set_on && patch->on && !desired.on && !ready) {
            portEXIT_CRITICAL(&lock);
            return false;
        }
#endif
        if (!writable() || !latest.feedback_valid || latest.state == POWER_BOARD_FAULT ||
            !light_patch(&desired, *patch)) {
            portEXIT_CRITICAL(&lock);
            return false;
        }
#ifdef HUB_SW2_SAMPLE
        identify_until = 0;
        clamp_brightness();
#endif
        if (!light_same(before, desired)) ++version;
        if (patch->set_on && !patch->on && (before.on || sw2.report.active || sw2.raw))
            sw2_cancel(&sw2);
    }
    out->target = desired;
    out->version = version;
    out->applied_version = applied_version;
    out->output = latest;
    out->supply = latest_supply;
#ifdef HUB_SW2_SAMPLE
    out->web_start_ready = ready && !desired.on;
    out->min_pct = sw2.min_pct;
    out->max_pct = sw2.max_pct;
#endif
#ifdef HUB_LOAD_BENCH
    out->fixture = true;
#else
    out->fixture = false;
#endif
    portEXIT_CRITICAL(&lock);
    return true;
}

// Commit each read/modify/write under one short lock, including toggles.
// Only the power task consumes the resulting intent, once per control tick.
static bool submit(light_op_t op, unsigned value)
{
    portENTER_CRITICAL(&lock);
    light_target_t before = desired;
    bool accepted = writable() && light_change(&desired, op, value);
#ifdef HUB_SW2_SAMPLE
    if (accepted && !before.on && desired.on) {
        desired = before;
        accepted = false;
    }
    lamp_snapshot();
    clamp_brightness();
#endif
    if (!light_same(before, desired)) ++version;
    if (accepted && !desired.on && (op == LIGHT_POWER || op == LIGHT_TOGGLE))
        sw2_cancel(&sw2);
    portEXIT_CRITICAL(&lock);
    return accepted;
}

bool light_set_power(bool on) { return submit(LIGHT_POWER, on); }
bool light_toggle(void) { return submit(LIGHT_TOGGLE, 0); }
bool light_set_brightness(unsigned pct) { return submit(LIGHT_BRIGHTNESS, pct); }
bool light_set_cct(unsigned k) { return submit(LIGHT_CCT, k); }

void light_snapshot(light_snapshot_t *out)
{
    power_report_t p;
    power_snapshot(&p);
    *out = (light_snapshot_t){
        .frame = p.light, .commanded_warm = p.warm, .commanded_cool = p.cool,
        .read_valid = p.feedback_valid, .en = p.feedback.en,
        .read_warm = p.feedback.warm, .read_cool = p.feedback.cool,
        .scale_ppm = p.limit.scale_ppm, .reason = p.limit.reason, .updated_ms = p.updated_ms,
    };
}

void power_snapshot(power_report_t *report)
{
    portENTER_CRITICAL(&lock);
    *report = latest;
    portEXIT_CRITICAL(&lock);
}

static void handle_boot(reset_button_t *button, bool down, bool allowed, bool rehearsal, int64_t now)
{
    reset_event_t event = reset_scan(button, down, allowed, rehearsal, now);
    if (!event) return;
    if (event == RESET_EXECUTE && !hub_claim(HUB_RESETTING)) {
        button->report.phase = RESET_WAIT;
        button->report.result = event = RESET_BLOCKED;
    }
    ESP_LOGI("sw1", "%s held=%u ms rehearsal=%d", reset_event_name(event),
             button->report.held_ms, button->report.rehearsal);
}

// This task is the sole output writer. It runs independently of I2C,
// network traffic and PD backoff. It never waits for the PD worker.
static void power_task(void *arg)
{
    power_control_t ctl = {0};
    reset_button_t reset = {0};
    unsigned generation = hub_ota_generation();
#ifdef HUB_LOAD_BENCH
    bench_t bench = {0};
#elif defined(HUB_SW2_SAMPLE)
    sw2_sample_t sample = {0};
    esp_timer_handle_t latch = NULL;
    const esp_timer_create_args_t args = {
        .callback = latch_wake, .arg = xTaskGetCurrentTaskHandle(), .name = "pwm_latch",
    };
    if (esp_timer_create(&args, &latch) != ESP_OK) latch = NULL;
#endif
    for (;;) {
        pd_report_t pd;
        pd_snapshot(&pd);
        unsigned keys = board_keys();
        int64_t now = esp_timer_get_time() / 1000;
        unsigned current = hub_ota_generation();
        bool allowed = hub_operation() == HUB_NORMAL && current == generation;
        generation = current;
        bool rehearsal = false;
#ifdef HUB_LOAD_BENCH
        // A key cancel, Wi-Fi loss, timeout or second press must not silently
        // turn a non-destructive rehearsal into a credential erase.
        rehearsal = bench.report.reset_inhibited;
        // During a load test BOOT is an emergency stop. Consume that entire
        // press, including its release, without starting a factory reset.
        allowed = allowed && (bench.report.mode == BENCH_HINTS || bench.report.state == BENCH_IDLE ||
                              bench.report.state == BENCH_FAULT);
#elif defined(HUB_SW2_SAMPLE)
        // A BOOT press that cuts a live output cannot also erase preferences.
        allowed = allowed && !ctl.report.released && !ctl.report.sw2.intent.on;
#endif
        handle_boot(&reset, (keys & BOARD_BOOT) != 0, allowed, rehearsal, now);
        ctl.report.reset = reset.report;
        hub_operation_t operation = hub_operation();
        bool busy = operation == HUB_UPDATING || operation == HUB_RESETTING;
        ctl.report.ota_generation = operation == HUB_UPDATING ? hub_ota_generation() : 0;
        portENTER_CRITICAL(&lock);
        light_target_t before = desired;
#ifdef HUB_SW2_SAMPLE
        lamp_input_t input = lamp_snapshot();
        clamp_brightness();
        // Only a remote target write can raise the intent between
        // scans. Detect that edge before this tick processes local gestures.
        bool web_start = before.on && !ctl.report.sw2.intent.on;
#endif
#ifdef HUB_LOAD_BENCH
        bench_command_t cmd = pending;
        starting_test = cmd.mode != BENCH_NONE;
        pending = (bench_command_t){0};
        if (busy) cmd = (bench_command_t){.mode = BENCH_STOP};
        // Unarmed gestures exercise the same logic, with outputs inhibited.
        // Discard pending input across arm, mode and emergency-stop boundaries.
        if (cmd.mode || (bench.report.state != BENCH_IDLE && bench.report.mode != BENCH_LOCAL)) {
            light_change(&desired, LIGHT_POWER, 0);
            sw2_cancel(&sw2);
        }
#endif
        if (busy || (keys & BOARD_BOOT) || reset.report.phase == RESET_RELEASE) sw2_cancel(&sw2);
        sw2_scan(&sw2, &desired, keys, now);
        if (!light_same(before, desired)) ++version;
        uint64_t sampled_version = version;
        ctl.report.sw2 = sw2.report;
#ifndef HUB_LOAD_BENCH
        light_target_t target = desired;
#ifdef HUB_SW2_SAMPLE
        // RESET_WAIT is normal while EN is released. Only the initial
        // OFF -> Identify edge requires RESET_READY via SAMPLE_WEB_START.
        if (keys || operation != HUB_NORMAL || now >= identify_until ||
            !latest.sample_source_ready || sw2.report.active || !light_same(before, desired))
            identify_until = 0;
        if (identify_until) {
            if (target.on) {
                target.cct_k = target.cct_k > 3800 ? LIGHT_WARM_K : LIGHT_COOL_K;
            } else {
                web_start = identify_start;
                identify_start = false;
                target.on = true;
                target.brightness_pct = 1;
            }
        }
#endif
#endif
        portEXIT_CRITICAL(&lock);
        power_state_t previous = ctl.report.state;
#ifdef HUB_LOAD_BENCH
        bench_state_t prior = bench.report.state;
        // Never invent calibrated production profiles for fixture measurements.
        ctl.report.limit = power_limit(&config, &pd.status, (power_request_t){0}, now);
        bench_step(&bench, &ctl.report, &pd.status, cmd, keys, now);
#elif defined(HUB_SW2_SAMPLE)
        sw2_sample_mode_t mode = (keys & BOARD_BOOT) || operation == HUB_RESETTING ? SAMPLE_STOP :
                                 operation == HUB_UPDATING ? SAMPLE_OTA_PAUSE : SAMPLE_NORMAL;
        if (web_start) {
            mode = allowed && operation == HUB_NORMAL && !keys && reset.report.phase == RESET_READY ?
                   SAMPLE_WEB_START : SAMPLE_STOP;
        }
        bool keep = sw2_sample_step(&sample, &ctl, &pd.status, target, input, mode, now);
#else
        if (operation == HUB_UPDATING) {
            target.on = false;
            power_light_step(&ctl, &config, &pd.status, target, now);
        } else if (busy) {
            power_step(&ctl, &config, &pd.status, (power_request_t){0}, now);
            ctl.light = (light_control_t){0};
        } else if (reset.report.phase == RESET_HELD && reset.report.held_ms >= SW1_PREPARE_MS &&
                   reset.report.held_ms < SW1_HINT_END_MS) {
            power_hint_step(&ctl, &config, &pd.status, target, reset_flash(reset.report.held_ms), now);
        } else {
            power_light_step(&ctl, &config, &pd.status, target, now);
        }
#endif
        portENTER_CRITICAL(&lock);
#ifdef HUB_LOAD_BENCH
        if (prior != BENCH_IDLE && (bench.report.state == BENCH_IDLE || bench.report.state == BENCH_FAULT)) {
            if (desired.on) sampled_version = ++version;
            light_change(&desired, LIGHT_POWER, 0);
            sw2_cancel(&sw2);
            sw2.report.intent = desired;
            ctl.report.sw2 = sw2.report;
        }
        test_report = bench.report;
        starting_test = false;
#elif defined(HUB_SW2_SAMPLE)
        if (!keep || sample.resume_until) identify_until = 0;
        if (!keep) {
            if (desired.on) ++version;
            light_change(&desired, LIGHT_POWER, 0);
            sw2_cancel(&sw2);
            sw2.report.intent = desired;
            ctl.report.sw2 = sw2.report;
            sampled_version = version;
        }
#endif
        latest = ctl.report;
        latest_supply = pd.status;
        applied_version = sampled_version;
        portEXIT_CRITICAL(&lock);
        if (previous != POWER_BOARD_FAULT && ctl.report.state == POWER_BOARD_FAULT)
            ESP_LOGE("power", "Output feedback failed, disabled until reboot");
#ifdef HUB_SW2_SAMPLE
        // Allow two 2 kHz periods for the smaller duty to latch. If the
        // optional wakeup is unavailable, keep the ordinary control cadence.
        if (latch && sw2_sample_latch_pending(&ctl.report)) {
            ulTaskNotifyTake(pdTRUE, 0);
            if (esp_timer_start_once(latch, 1000) == ESP_OK) {
                ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(POWER_TICK_MS) + 1);
                continue;
            }
        }
#endif
        // No catch-up burst of PWM writes if a tick was missed.
        vTaskDelay(pdMS_TO_TICKS(POWER_TICK_MS));
    }
}

esp_err_t power_wait_idle(unsigned ota_generation)
{
    int64_t deadline = esp_timer_get_time() + (LIGHT_OFF_MS + 300) * 1000;
    while (esp_timer_get_time() < deadline) {
        power_report_t report;
        power_snapshot(&report);
        if (report.state == POWER_BOARD_FAULT) return ESP_ERR_INVALID_STATE;
        int64_t age = esp_timer_get_time() / 1000 - report.updated_ms;
        if (report.updated_ms > 0 && age >= 0 && age < 100 &&
            report.ota_generation == ota_generation && power_output_off(&report)) return ESP_OK;
        vTaskDelay(1);
    }
    return ESP_ERR_TIMEOUT;
}

esp_err_t power_wait_off(int64_t request_sample_ms)
{
    int64_t deadline = esp_timer_get_time() + 100000;
    while (esp_timer_get_time() < deadline) {
        power_report_t report;
        power_snapshot(&report);
        if (report.state == POWER_BOARD_FAULT) return ESP_ERR_INVALID_STATE;
        if (power_off_confirmed(&report, request_sample_ms)) return ESP_OK;
        vTaskDelay(1);
    }
    return ESP_ERR_TIMEOUT;
}

esp_err_t power_start(void)
{
    power_limit_t check;
    if (!power_selftest(&check) || !light_selftest()) return ESP_ERR_INVALID_STATE;
    settings_report_t saved;
    settings_snapshot(&saved);
    desired = (light_target_t){.brightness_pct = saved.stored.pct, .cct_k = saved.stored.k};
#ifdef HUB_SW2_SAMPLE
    lamp_snapshot();
    clamp_brightness();
#endif
    sw2.report.last_direction = saved.stored.direction;
    sw2.report.intent = desired;
    latest.sw2 = sw2.report;
    latest.light.target = desired;
    latest.light.cct_k = desired.cct_k;
#ifdef HUB_8S_OUTPUT
    const esp_timer_create_args_t args = {.callback = guard_expired, .name = "output_guard"};
    esp_err_t err = esp_timer_create(&args, &guard);
    if (err != ESP_OK) return err;
#endif
#ifdef HUB_LOAD_BENCH
    err = esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_STA_DISCONNECTED, disconnect_stop, NULL);
    if (err != ESP_OK) return err;
#endif
    return xTaskCreate(power_task, "hub_power", 6144, NULL, 7, NULL) == pdPASS
           ? ESP_OK : ESP_ERR_NO_MEM;
}

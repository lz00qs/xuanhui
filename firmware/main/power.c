#include "power.h"
#ifdef XH_BLE_CONTROL
#include "xuanhui-hub.h"
#endif
#include "pd.h"
#include "settings.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#ifdef XH_LOAD_BENCH
#include "bench.h"
#include "esp_system.h"
#include "esp_wifi.h"
#else
#include "lamp-control.h"
#include "esp_system.h"
#endif

#ifdef XH_LOAD_BENCH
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
static light_target_t desired = XH_LIGHT_DEFAULT_TARGET;
static wheel_t wheel;
static power_report_t latest;
static pd_status_t latest_supply;
static uint64_t version = 1, applied_version;

#ifdef XH_LOAD_BENCH
static bench_command_t pending;
static bench_report_t test_report;
static bool starting_test;
#endif
static esp_timer_handle_t guard;

// Secondary software deadline, independent of scheduling the power task.
// A missed stop must reboot into the unarmed state, never auto-retry.
static void guard_expired(void *arg)
{
    esp_restart();
}

#ifndef XH_LOAD_BENCH
// Identify is a short overlay. Never write it into the control intent or memory.
static int64_t identify_until;
static bool identify_start;

bool power_identify(void)
{
#ifdef XH_BLE_CONTROL
    if (network_pair_state() != XH_PAIR_IDLE) return false;
#endif
    int64_t now = esp_timer_get_time() / 1000;
    portENTER_CRITICAL(&lock);
    bool ready = xh_operation() == XH_NORMAL &&
                 !identify_until && !wheel.raw && !wheel.report.active &&
                 (desired.on ? latest.released && latest.sample_source_ready &&
                               latest.feedback_valid && latest.feedback.en :
                  lamp_control_web_ready(&latest, &wheel, xh_operation(), now));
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
    if (pct < wheel.min_pct) pct = wheel.min_pct;
    if (pct > wheel.max_pct) pct = wheel.max_pct;
    return pct != desired.brightness_pct && light_change(&desired, LIGHT_BRIGHTNESS, pct);
}

// Called before the task starts or under the target lock. The settings
// accessor only copies its RAM snapshot and never calls back into power.
static lamp_input_t lamp_snapshot(void)
{
    lamp_input_t input = lamp_input_defaults(settings_lamp_input());
    if (wheel.min_pct != input.min_pct || wheel.max_pct != input.max_pct) {
        wheel_cancel(&wheel);
        wheel.min_pct = input.min_pct;
        wheel.max_pct = input.max_pct;
    }
    return input;
}
#endif

#ifdef XH_LOAD_BENCH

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
                  (xh_operation() == XH_NORMAL && latest.reset.phase == RESET_READY &&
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
#ifdef XH_BLE_CONTROL
    if (network_pair_state() != XH_PAIR_IDLE) return false;
#endif
#ifdef XH_LOAD_BENCH
    if (pending.mode || starting_test || test_report.state != BENCH_IDLE) return false;
#endif
    xh_operation_t operation = xh_operation();
    return operation == XH_NORMAL || operation == XH_SWITCHING;
}

// Merge updates into the current light target under the same lock.
// No allocation, I/O or JSON here.
bool power_light_view(const light_patch_t *patch, light_view_t *out)
{
    portENTER_CRITICAL(&lock);
#ifndef XH_LOAD_BENCH
    // A read or write can arrive immediately after saving, before the next tick.
    lamp_snapshot();
    if (clamp_brightness()) ++version;
    bool ready = !desired.on && writable() && lamp_control_web_ready(&latest, &wheel, xh_operation(),
                                                     esp_timer_get_time() / 1000);
#endif
    if (patch) {
        light_target_t before = desired;
#ifndef XH_LOAD_BENCH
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
#ifndef XH_LOAD_BENCH
        identify_until = 0;
        clamp_brightness();
#endif
        if (!light_same(before, desired)) ++version;
        if (patch->set_on && !patch->on && (before.on || wheel.report.active || wheel.raw))
            wheel_cancel(&wheel);
    }
    out->target = desired;
    out->version = version;
    out->applied_version = applied_version;
    out->output = latest;
    out->supply = latest_supply;
#ifndef XH_LOAD_BENCH
    out->web_start_ready = ready && !desired.on;
    out->min_pct = wheel.min_pct;
    out->max_pct = wheel.max_pct;
#endif
#ifdef XH_LOAD_BENCH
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
#ifndef XH_LOAD_BENCH
    if (accepted && !before.on && desired.on) {
        desired = before;
        accepted = false;
    }
    lamp_snapshot();
    clamp_brightness();
#endif
    if (!light_same(before, desired)) ++version;
    if (accepted && !desired.on && (op == LIGHT_POWER || op == LIGHT_TOGGLE))
        wheel_cancel(&wheel);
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
#ifdef XH_BLE_CONTROL
    unsigned held = button->report.held_ms;
    if (event == RESET_EARLY && allowed) {
        if ((!button->pair_only && held < 1000) ||
            (held >= SW1_PAIR_MIN_MS && held <= SW1_PAIR_MAX_MS))
            network_button_release(button->pressed, held);
        button->pair_only = false;
    }
#endif
    if (event == RESET_EXECUTE && !xh_claim(XH_RESETTING)) {
        button->report.phase = RESET_WAIT;
        button->report.result = event = RESET_BLOCKED;
    }
    ESP_LOGI("xh_sw1", "%s held=%u ms rehearsal=%d", reset_event_name(event),
             button->report.held_ms, button->report.rehearsal);
}

#ifdef XH_BLE_CONTROL
typedef struct {
    xh_pair_state_t state;
    int64_t edge, started, clear_until;
    unsigned raw;
    bool armed, decided;
} pair_ui_t;

// A single stuck switch, a pre-held wheel or a pairing approval must
// never clear existing credentials. Require two independent right holds
// with an observed release in between. The network owner rechecks capacity.
static void recovery_keys(pair_ui_t *ui, unsigned keys, int64_t now)
{
    if (ui->clear_until && now >= ui->clear_until) {
        ui->clear_until = 0;
        ui->armed = false;
    }
    if (ui->raw != keys) {
        bool pressed = ui->armed && !ui->raw && keys == WHEEL_RIGHT;
        if (!pressed) {
            bool first = ui->armed && ui->raw == WHEEL_RIGHT && !keys &&
                         !ui->clear_until && now - ui->edge >= 6000;
            ui->clear_until = first ? now + 10000 : 0;
            ui->armed = false;
        }
        ui->raw = keys;
        ui->edge = now;
    }
    if (!keys && now - ui->edge >= SW1_RELEASE_MS) ui->armed = true;
    if (ui->armed && keys == WHEEL_RIGHT && ui->clear_until && now - ui->edge >= 2000) {
        ui->armed = false;
        ui->clear_until = 0;
        ui->decided = network_pair_clear_bonds();
    }
}

// Require an observed all-up interval after the request. A wheel gesture
// already held, a chord or a rejected request must not authorize another.
static void pair_keys(pair_ui_t *ui, xh_pair_state_t state, unsigned keys, int64_t now)
{
    if (ui->state != state)
        *ui = (pair_ui_t){.state = state, .raw = keys, .edge = now};
    if (state == XH_PAIR_OPEN && !ui->decided) {
        recovery_keys(ui, keys, now);
        return;
    }
    if (state != XH_PAIR_PENDING || ui->decided) return;
    if (ui->raw != keys) {
        if (ui->raw && keys) ui->armed = false;
        ui->raw = keys;
        ui->edge = now;
    }
    if (now - ui->edge < WHEEL_DEBOUNCE_MS) return;
    if (!keys) ui->armed = true;
    else if (ui->armed && (keys == WHEEL_MIDDLE || keys == WHEEL_LEFT)) {
        ui->decided = true;
        network_pair_decide(keys == WHEEL_MIDDLE);
    } else ui->armed = false;
}

static float pair_level(pair_ui_t *ui, bool ready, int64_t now)
{
    // Start the pattern only after PD stability, boost settling and readback.
    if (!ready) ui->started = 0;
    if (!ui->started) ui->started = now;
    int64_t elapsed = now - ui->started;
    if (ui->state == XH_PAIR_PENDING) {
        // Insert a dark gap before the first flash and before steady light.
        if (elapsed < SW1_FLASH_MS) return 0;
        elapsed -= SW1_FLASH_MS;
        return elapsed >= 3 * SW1_FLASH_PERIOD_MS ||
               elapsed % SW1_FLASH_PERIOD_MS < SW1_FLASH_MS ? SW1_HINT_PCT : 0;
    }
    float t = (elapsed % 2800) / 1400.0f;
    if (t > 1) t = 2 - t;
    return 0.5f + (SW1_HINT_PCT - 0.5f) * t * t * (3 - 2 * t);
}
#endif

// This task is the sole output writer. It runs independently of I2C,
// network traffic and PD backoff. It never waits for the PD worker.
static void power_task(void *arg)
{
    power_control_t ctl = {0};
    reset_button_t reset = {0};
    unsigned generation = xh_ota_generation();
#ifdef XH_LOAD_BENCH
    bench_t bench = {0};
#else
    lamp_control_t sample = {0};
#ifdef XH_BLE_CONTROL
    pair_ui_t pairing = {0};
    bool fault_press = false;
#endif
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
        unsigned current = xh_ota_generation();
        bool allowed = xh_operation() == XH_NORMAL && current == generation;
        generation = current;
        bool rehearsal = false;
#ifdef XH_LOAD_BENCH
        // A key cancel, Wi-Fi loss, timeout or second press must not silently
        // turn a non-destructive rehearsal into a credential erase.
        rehearsal = bench.report.reset_inhibited;
        // During a load test BOOT is an emergency stop. Consume that entire
        // press, including its release, without starting a factory reset.
        allowed = allowed && (bench.report.mode == BENCH_HINTS || bench.report.state == BENCH_IDLE ||
                              bench.report.state == BENCH_FAULT);
#elif defined(XH_BLE_CONTROL)
        // A live press stops the lamp immediately. Continuing to hold it
        // can request pairing, never authorize developer mode or a reset.
        if ((keys & BOARD_BOOT) && !reset.down && reset.report.phase == RESET_READY) {
            if (!sample.indicating && (ctl.report.released || ctl.report.wheel.intent.on))
                reset.pair_only = true;
            fault_press = ctl.report.state == POWER_BOARD_FAULT && !reset.pair_only &&
                          now >= SW1_BOOT_GUARD_MS;
        }
        if (keys & WHEEL_MASK) fault_press = false;
        bool releasing = reset.report.phase == RESET_RELEASE;
#else
        // A BOOT press that cuts a live output cannot also erase preferences.
        allowed = allowed && !ctl.report.released && !ctl.report.wheel.intent.on;
#endif
        handle_boot(&reset, (keys & BOARD_BOOT) != 0, allowed, rehearsal, now);
        ctl.report.reset = reset.report;
        xh_operation_t operation = xh_operation();
        bool busy = operation == XH_UPDATING || operation == XH_RESETTING;
        ctl.report.ota_generation = operation == XH_UPDATING ? xh_ota_generation() : 0;
#ifdef XH_BLE_CONTROL
        xh_pair_state_t pair = network_pair_state();
        bool controls = operation == XH_NORMAL && reset.report.phase == RESET_READY;
        // A latched output fault must never clear itself or restore ON.
        // An explicit 2 s press, released with EN low, requests a cold
        // control restart without erasing settings or invoking OTA.
        if (fault_press && releasing && controls && !keys && pair == XH_PAIR_IDLE && !network_pair_granted() &&
            ctl.report.state == POWER_BOARD_FAULT && reset.report.result == RESET_EARLY &&
            reset.report.held_ms >= 1500 && reset.report.held_ms <= 2500) {
            bool high = true;
            if (board_read_en(&high) == ESP_OK && !high && xh_claim(XH_UPDATING))
                esp_restart();
        }
        if (!allowed || reset.report.phase == RESET_WAIT || (controls && !keys)) fault_press = false;
        pair_keys(&pairing, controls ? pair : XH_PAIR_IDLE, keys, now);
#endif
        portENTER_CRITICAL(&lock);
        light_target_t before = desired;
#ifndef XH_LOAD_BENCH
        lamp_input_t input = lamp_snapshot();
        clamp_brightness();
        // Only a remote target write can raise the intent between
        // scans. Detect that edge before this tick processes local gestures.
        bool web_start = before.on && !ctl.report.wheel.intent.on;
#endif
#ifdef XH_LOAD_BENCH
        bench_command_t cmd = pending;
        starting_test = cmd.mode != BENCH_NONE;
        pending = (bench_command_t){0};
        if (busy) cmd = (bench_command_t){.mode = BENCH_STOP};
        // Unarmed gestures exercise the same logic, with outputs inhibited.
        // Discard pending input across arm, mode and emergency-stop boundaries.
        if (cmd.mode || (bench.report.state != BENCH_IDLE && bench.report.mode != BENCH_LOCAL)) {
            light_change(&desired, LIGHT_POWER, 0);
            wheel_cancel(&wheel);
        }
#endif
#ifdef XH_BLE_CONTROL
        if (pair != XH_PAIR_IDLE) wheel_cancel(&wheel);
#endif
        if (busy || (keys & BOARD_BOOT) || reset.report.phase == RESET_RELEASE) wheel_cancel(&wheel);
        wheel_scan(&wheel, &desired, keys, now);
        if (!light_same(before, desired)) ++version;
        uint64_t sampled_version = version;
        ctl.report.wheel = wheel.report;
#ifndef XH_LOAD_BENCH
        light_target_t target = desired;
        // RESET_WAIT is normal while EN is released. Only the initial
        // OFF -> Identify edge requires RESET_READY via SAMPLE_WEB_START.
        if (keys || operation != XH_NORMAL || now >= identify_until ||
            !latest.sample_source_ready || wheel.report.active || !light_same(before, desired))
            identify_until = 0;
#ifdef XH_BLE_CONTROL
        if (pair != XH_PAIR_IDLE) identify_until = 0;
#endif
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
        portEXIT_CRITICAL(&lock);
        power_state_t previous = ctl.report.state;
#ifdef XH_LOAD_BENCH
        bench_state_t prior = bench.report.state;
        // Never invent calibrated production profiles for fixture measurements.
        ctl.report.limit = power_limit(&config, &pd.status, (power_request_t){0}, now);
        bench_step(&bench, &ctl.report, &pd.status, cmd, keys, now);
#else
        lamp_control_mode_t mode = (keys & BOARD_BOOT) || operation == XH_RESETTING ? SAMPLE_STOP :
                                 operation == XH_UPDATING ? SAMPLE_OTA_PAUSE : SAMPLE_NORMAL;
        if (web_start) {
            mode = allowed && operation == XH_NORMAL && !keys && reset.report.phase == RESET_READY ?
                   SAMPLE_WEB_START : SAMPLE_STOP;
        }
#ifdef XH_BLE_CONTROL
        int64_t held = now - reset.pressed;
        if (operation == XH_NORMAL && held >= SW1_PREPARE_MS && held < SW1_HINT_END_MS &&
            (reset.report.phase == RESET_HELD ||
             (reset.report.phase == RESET_RELEASE && reset.report.held_ms >= SW1_CONFIRM_MS))) {
            mode = SAMPLE_HINT;
            sample.hint_pct = reset_flash(held) ? SW1_HINT_PCT : 0;
        } else if (controls && pair != XH_PAIR_IDLE && !pairing.decided &&
                   !(keys & BOARD_BOOT) && !target.on) {
            mode = SAMPLE_HINT;
            sample.hint_pct = pair_level(&pairing, sample.indicating &&
                                        ctl.report.state == POWER_RUNNING, now);
        }
#endif
        bool keep = lamp_control_step(&sample, &ctl, &pd.status, target, input, mode, now);
#endif
        portENTER_CRITICAL(&lock);
#ifdef XH_LOAD_BENCH
        if (prior != BENCH_IDLE && (bench.report.state == BENCH_IDLE || bench.report.state == BENCH_FAULT)) {
            if (desired.on) sampled_version = ++version;
            light_change(&desired, LIGHT_POWER, 0);
            wheel_cancel(&wheel);
            wheel.report.intent = desired;
            ctl.report.wheel = wheel.report;
        }
        test_report = bench.report;
        starting_test = false;
#else
        if (!keep || sample.resume_until) identify_until = 0;
        if (!keep) {
            if (desired.on) ++version;
            light_change(&desired, LIGHT_POWER, 0);
            wheel_cancel(&wheel);
            wheel.report.intent = desired;
            ctl.report.wheel = wheel.report;
            sampled_version = version;
        }
#endif
        latest = ctl.report;
        latest_supply = pd.status;
        applied_version = sampled_version;
        portEXIT_CRITICAL(&lock);
        if (previous != POWER_BOARD_FAULT && ctl.report.state == POWER_BOARD_FAULT)
            ESP_LOGE("xh_power", "Output feedback failed, disabled until reboot");
#ifndef XH_LOAD_BENCH
        // Allow two 2 kHz periods for the smaller duty to latch. If the
        // optional wakeup is unavailable, keep the ordinary control cadence.
        if (latch && lamp_control_latch_pending(&ctl.report)) {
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
#ifndef XH_LOAD_BENCH
    lamp_snapshot();
    clamp_brightness();
#endif
    wheel.report.last_direction = saved.stored.direction;
    wheel.report.intent = desired;
    latest.wheel = wheel.report;
    latest.light.target = desired;
    latest.light.cct_k = desired.cct_k;
    const esp_timer_create_args_t args = {.callback = guard_expired, .name = "output_guard"};
    esp_err_t err = esp_timer_create(&args, &guard);
    if (err != ESP_OK) return err;
#ifdef XH_LOAD_BENCH
    err = esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_STA_DISCONNECTED, disconnect_stop, NULL);
    if (err != ESP_OK) return err;
#endif
    return xTaskCreate(power_task, "xh_power", 6144, NULL, 7, NULL) == pdPASS
           ? ESP_OK : ESP_ERR_NO_MEM;
}

#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "board.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "esp_log.h"
#include <stdlib.h>
#ifndef XH_LOAD_BENCH
#include "pdm.h"
#include "esp_intr_alloc.h"
#include "soc/interrupts.h"
#include "soc/ledc_struct.h"
#include "soc/gpio_struct.h"
// Access the register storage directly in the fixture. The driver sees hooks.
#undef GPIO
#undef LEDC
gpio_dev_t GPIO;
ledc_dev_t LEDC;
static unsigned dim_inputs;
esp_err_t gpio_input_enable(gpio_num_t pin)
{
    assert(pin == 7 || pin == 10);
    dim_inputs |= 1U << pin;
    return ESP_OK;
}
static void (*carrier)(void *);

esp_err_t esp_intr_alloc(int source, int flags, void (*fn)(void *), void *arg, void *handle)
{
    assert(source == ETS_LEDC_INTR_SOURCE && flags == (ESP_INTR_FLAG_IRAM | ESP_INTR_FLAG_LEVEL1));
    assert(fn && !carrier && !handle && !arg);
    carrier = fn;
    return ESP_OK;
}
#endif

static const char *fault;
static bool injected, od, inputs, timer_ready, allow_release, q1_low;
static int level[11] = {[6] = 1, [7] = 1, [10] = 1}; // Stale high latches
static bool plain_gpio[11];
static uint32_t pending[2], duty[2];
static uint32_t phase;
static int writes, logs;
static bool pulling;
static char last_log[100];

static bool fail_once(const char *site)
{
    if (injected || strcmp(fault, site)) return false;
    injected = true;
    return true;
}

void capture_log(const char *format, ...)
{
    va_list args;
    va_start(args, format);
    vsnprintf(last_log, sizeof(last_log), format, args);
    va_end(args);
    ++logs;
}

esp_err_t gpio_pullup_en(int pin)
{
    assert(pin == 6 && od && !level[6] && allow_release);
    if (fail_once("pullup")) return ESP_FAIL;
    pulling = true;
    return ESP_OK;
}

esp_err_t gpio_pullup_dis(int pin)
{
    assert(pin == 6 && !level[6]);
    if (pulling && fail_once("pulldown")) return ESP_FAIL;
    pulling = false;
    return ESP_OK;
}

esp_err_t gpio_set_level(int pin, uint32_t value)
{
    assert(pin == 6 || pin == 7 || pin == 10);
    if (value) {
        assert(value == 1 && pin == 6 && od && allow_release);
        if (fail_once("release")) return ESP_FAIL;
    } else if (pin == 6 && allow_release && fail_once("off")) {
        return ESP_FAIL;
    }
    level[pin] = value;
    return ESP_OK;
}

esp_err_t gpio_config(const gpio_config_t *cfg)
{
    assert(!cfg->pull_down_en && !cfg->intr_type);
    if (cfg->pin_bit_mask == (1U << 6)) {
        assert(!level[6] && cfg->mode == GPIO_MODE_INPUT_OUTPUT_OD && !cfg->pull_up_en);
        if (fail_once("en_config")) return ESP_FAIL;
        od = true;
    } else {
        assert(cfg->pin_bit_mask == ((1U << 9) | 7U));
        assert(cfg->mode == GPIO_MODE_INPUT && cfg->pull_up_en == GPIO_PULLUP_ENABLE);
        if (fail_once("inputs")) return ESP_FAIL;
        inputs = true;
    }
    return ESP_OK;
}

int gpio_get_level(int pin)
{
    if (pin == 6) {
        assert(od);
        return fail_once("en_high") || (level[6] && !q1_low);
    }
    assert(inputs && (pin == 0 || pin == 1 || pin == 2 || pin == 9));
    return level[pin];
}

esp_err_t gpio_set_direction(int pin, int mode)
{
    assert((pin == 7 || pin == 10) && !level[pin] && mode == GPIO_MODE_OUTPUT);
    if (fail_once("dim_gpio")) return ESP_FAIL;
    plain_gpio[pin] = true;
    return ESP_OK;
}

esp_err_t gpio_set_pull_mode(int pin, int pull)
{
    assert((pin == 7 || pin == 10) && pull == GPIO_PULLDOWN_ONLY);
    return ESP_OK;
}

static void check_safe_gpio(void)
{
    assert(od && !level[6] && plain_gpio[7] && plain_gpio[10] && !level[7] && !level[10]);
}

esp_err_t ledc_timer_config(const ledc_timer_config_t *cfg)
{
    check_safe_gpio();
    assert(!timer_ready && cfg->speed_mode == LEDC_LOW_SPEED_MODE && cfg->timer_num == LEDC_TIMER_0);
    assert(cfg->freq_hz == 2000 && cfg->duty_resolution == 13 && cfg->clk_cfg == LEDC_USE_XTAL_CLK);
    if (fail_once("timer")) return ESP_FAIL;
    timer_ready = true;
    return ESP_OK;
}

uint32_t ledc_get_freq(int mode, int timer)
{
    assert(timer_ready && mode == LEDC_LOW_SPEED_MODE && timer == LEDC_TIMER_0);
    return fail_once("frequency") ? 1999 : 2000;
}

esp_err_t ledc_channel_config(const ledc_channel_config_t *cfg)
{
    assert(timer_ready && cfg->speed_mode == LEDC_LOW_SPEED_MODE && cfg->timer_sel == LEDC_TIMER_0);
    assert(!cfg->duty && !cfg->hpoint && !cfg->flags.output_invert && !level[6]);
    assert((cfg->channel == 0 && cfg->gpio_num == 10) || (cfg->channel == 1 && cfg->gpio_num == 7));
    assert(plain_gpio[cfg->gpio_num]);
    plain_gpio[cfg->gpio_num] = false; // Even a failed call may have switched the mux.
    return fail_once(cfg->channel ? "cool" : "warm") ? ESP_FAIL : ESP_OK;
}

uint32_t ledc_get_duty(int mode, int ch)
{
    assert(mode == LEDC_LOW_SPEED_MODE && (ch == 0 || ch == 1));
    return fail_once("duty") ? 1 : duty[ch];
}

esp_err_t ledc_set_duty(int mode, int ch, uint32_t value)
{
    assert(mode == LEDC_LOW_SPEED_MODE && (ch == 0 || ch == 1));
#ifndef XH_LOAD_BENCH
    assert(value <= 8192);
#else
    assert(value <= 8191);
#endif
    assert(!value || (level[6] && !q1_low));
    ++writes;
    if (ch == 1 && fail_once("set_duty")) return ESP_FAIL;
    pending[ch] = value;
    return ESP_OK;
}

esp_err_t ledc_set_duty_with_hpoint(int mode, int ch, uint32_t value, uint32_t hpoint)
{
    assert(ch == 1 && hpoint == (value ? 8192 - value : 0));
    phase = hpoint;
    return ledc_set_duty(mode, ch, value);
}

int ledc_get_hpoint(int mode, int ch)
{
    assert(ch == 1 && mode == LEDC_LOW_SPEED_MODE);
    return phase;
}

esp_err_t ledc_update_duty(int mode, int ch)
{
    assert(mode == LEDC_LOW_SPEED_MODE && (ch == 0 || ch == 1));
    if (ch == 1 && fail_once("update_duty")) return ESP_FAIL;
    duty[ch] = pending[ch];
    return ESP_OK;
}

static void check_buttons(void)
{
    const int pins[] = {2, 1, 0, 9}; // Left is toward the USB-C connector.
    const char *names[] = {"SW2 left", "SW2 middle", "SW2 right", "SW1 BOOT"};
    logs = 0;
    board_scan_buttons(0); // All held on boot
    board_scan_buttons(900000);
    for (int i = 0; i < 4; ++i) {
        int pin = pins[i];
        int64_t t = (i + 1) * 1000000;
        level[pin] = 1;
        board_scan_buttons(t);
        level[pin] = 0;
        board_scan_buttons(t + 20000); // Short release must not arm the key.
        board_scan_buttons(t + 60000);
        level[pin] = 1;
        board_scan_buttons(t + 70000);
        board_scan_buttons(t + 100000);
        assert(logs == 2 * i);
        for (int high = 0; high <= 1; ++high) {
            t += 200000;
            level[pin] = high;
            board_scan_buttons(t);
            level[pin] = !high;
            board_scan_buttons(t + 10000);
            level[pin] = high;
            board_scan_buttons(t + 20000);
            board_scan_buttons(t + 49999);
            assert(logs == 2 * i + high);
            board_scan_buttons(t + 50000);
            board_scan_buttons(t + 150000);
            char expected[64];
            snprintf(expected, sizeof(expected), "%s GPIO%d %s", names[i], pin,
                     high ? "released" : "pressed");
            assert(logs == 2 * i + high + 1 && !strcmp(last_log, expected));
        }
    }
    assert(!level[6] && !writes);
}

#ifndef XH_LOAD_BENCH
static struct {
    bool active, task, high, unstable;
    unsigned registers, pins;
} sample;

// A skipped warm pulse followed by the minimum pulse, at 3% and 4655 K.
static void latch_warm(void)
{
    for (int i = 0; i < 2; ++i) {
        duty[i] = LEDC.channel_group[0].channel[i].duty.val >> 4;
        LEDC.channel_group[0].channel[i].duty_rd.duty_read = duty[i] << 4;
    }
    assert(duty[0] == 82 && duty[1] == 311);
    LEDC.timer_group[0].timer[0].value.timer_cnt = sample.high ? 200 : 40;
    GPIO.in.data = 1U << XH_BOARD_WARM_DIM;
}

ledc_dev_t *board_test_ledc(void)
{
    // The old task read timer, W, C, timer and only then started a second
    // timer bracket for the pads. Cross the boundary in that gap, if present.
    if (sample.active && sample.task && !sample.pins && ++sample.registers == 5)
        latch_warm();
    return &LEDC;
}

gpio_dev_t *board_test_gpio(void)
{
    if (sample.active) {
        assert(++sample.pins <= 2);
        // In a combined snapshot the first GPIO read now straddles the latch.
        if (sample.pins == 1) latch_warm();
        else if (sample.unstable) LEDC.timer_group[0].timer[0].value.timer_cnt = 20;
    }
    return &GPIO;
}

static void period(bool corrupt)
{
    assert(LEDC.int_ena.lstimer0_ovf);
    for (int i = 0; i < 2; ++i) {
        assert(LEDC.channel_group[0].channel[i].conf1.duty_start &&
               LEDC.channel_group[0].channel[i].conf0.low_speed_update);
        unsigned raw = LEDC.channel_group[0].channel[i].duty.val;
        unsigned hpoint = LEDC.channel_group[0].channel[i].hpoint.hpoint;
        assert(LEDC.channel_group[0].channel[i].conf0.sig_out_en == !!raw);
        // Every cool slot must retain a falling comparison at zero. This
        // catches both 82 -> 0 skips and strong-channel width changes.
        if (i == 1) assert((hpoint + (raw >> 4)) % XH_BOARD_PWM_PERIOD == 0);
        if (!raw) assert(!hpoint);
        LEDC.channel_group[0].channel[i].duty_rd.duty_read = corrupt ? 0 : raw;
        duty[i] = raw >> 4;
    }
    carrier(NULL);
}

static void check_muted(void)
{
    assert(!LEDC.int_ena.lstimer0_ovf);
    for (int i = 0; i < 2; ++i)
        assert(!LEDC.channel_group[0].channel[i].conf0.sig_out_en);
}

static void check_snapshot(void)
{
    const pdm_plan_t plan = {.total = 393, .density = 7, .weak_warm = true};
    board_feedback_t f = {0};
    allow_release = true;
    assert(board_release_en() == ESP_OK && board_set_pdm(plan) == ESP_OK);
    LEDC.timer_group[0].timer[0].value.timer_cnt = 500;
    period(false);
    assert(!duty[0] && duty[1] == 393);
    if (!strncmp(fault, "mute_", 5)) {
        GPIO.in.data = 1U << XH_BOARD_WARM_DIM;
        period(false);
        check_muted();
        // Neither a fresh plan nor a handoff to regular PWM can bypass a trip.
        if (!strcmp(fault, "mute_restart"))
            assert(board_set_pdm((pdm_plan_t){.total = 393, .density = 8, .weak_warm = true})
                   == ESP_ERR_INVALID_STATE);
        else
            assert(board_set_pwm(82, 311) == ESP_ERR_INVALID_STATE && !writes);
        check_muted();
        check_safe_gpio();
        assert(board_feedback(&f) == ESP_ERR_INVALID_STATE);
        return;
    }
    sample.task = !strncmp(fault, "task_", 5);
    sample.high = strstr(fault, "_high") != NULL;
    sample.unstable = strstr(fault, "_unstable") != NULL;
    if (sample.task) LEDC.timer_group[0].timer[0].value.timer_cnt = 8190;
    sample.active = true;
    esp_err_t status;
    if (sample.task) {
        status = board_feedback(&f);
        sample.active = false;
    } else {
        carrier(NULL);
        sample.active = false;
        if (sample.high || sample.unstable) check_muted();
        status = board_feedback(&f);
    }
    if (sample.high || sample.unstable) {
        assert(status == ESP_ERR_INVALID_STATE);
        check_muted();
        check_safe_gpio();
        assert(board_feedback(&f) == ESP_ERR_INVALID_STATE);
        if (sample.high) {
            assert(f.pdm.pad_faults == 1 && f.pdm.fault_mask == (1U << XH_BOARD_WARM_DIM));
            assert(f.pdm.fault_isr == !sample.task);
            assert(f.pdm.fault_first == 200 && f.pdm.fault_last == 200);
            assert(f.pdm.fault_warm == 82 && f.pdm.fault_cool == 311);
        } else {
            assert(!f.pdm.pad_faults && !f.pdm.fault_mask);
        }
    } else {
        assert(status == ESP_OK && f.en && f.warm == 82 && f.cool == 311);
        assert(!f.pdm.pad_faults && !f.pdm.fault_mask && !f.pdm.mismatches && !f.pdm.late);
        assert(LEDC.int_ena.lstimer0_ovf && board_off() == ESP_OK);
    }
    assert(sample.pins == 2 && f.pdm.sample_retries == (sample.unstable ? 2U : 1U));
}

static void check_density(void)
{
    board_feedback_t f;
    assert(dim_inputs == ((1U << 7) | (1U << 10)));
    pdm_plan_t plan = {.total = 342, .density = 1};
    assert(board_set_pdm(plan) == ESP_ERR_INVALID_STATE);
    allow_release = true;
    assert(board_release_en() == ESP_OK);
    assert(board_set_pdm((pdm_plan_t){.total = 83, .density = 1}) == ESP_ERR_INVALID_ARG);
    assert(board_set_pdm((pdm_plan_t){.total = 4097, .density = 1}) == ESP_ERR_INVALID_ARG);
    assert(board_set_pdm((pdm_plan_t){.total = 342, .density = 16}) == ESP_ERR_INVALID_ARG);
    assert(board_set_pwm(8192, 0) == ESP_OK);
    assert(board_set_pdm(plan) == ESP_ERR_INVALID_STATE);
    assert(board_set_pwm(0, 0) == ESP_OK);
    assert(board_set_pdm(plan) == ESP_OK);
    if (!strcmp(fault, "pad_cool") || !strcmp(fault, "pad_warm")) {
        // Keep both DUTY_R values correct and inject an actual high in the
        // inter-pulse gap. The pad monitor must independently mute both.
        LEDC.timer_group[0].timer[0].value.timer_cnt = 600;
        GPIO.in.data = 1U << (!strcmp(fault, "pad_cool") ? 7 : 10);
        period(false);
        assert(!LEDC.int_ena.lstimer0_ovf && !LEDC.channel_group[0].channel[0].conf0.sig_out_en &&
               !LEDC.channel_group[0].channel[1].conf0.sig_out_en);
        assert(board_feedback(&f) == ESP_ERR_INVALID_STATE);
        assert(!f.pdm.mismatches && f.pdm.pad_faults == 1 && f.pdm.fault_mask == GPIO.in.data);
        check_safe_gpio();
        return;
    }
    if (!strcmp(fault, "stalled") || !strcmp(fault, "mismatch")) {
        if (!strcmp(fault, "mismatch")) { period(true); period(true); }
        assert(board_feedback(&f) == ESP_ERR_INVALID_STATE && !LEDC.int_ena.lstimer0_ovf);
        check_safe_gpio();
        return;
    }
    LEDC.timer_group[0].timer[0].value.timer_cnt = 500;
    for (unsigned side = 0; side < 2; ++side) {
        plan.weak_warm = side;
        for (unsigned n = 1; n < PDM_SLOTS; ++n) {
            plan.density = n;
            assert(board_set_pdm(plan) == ESP_OK);
            unsigned pulses = 0;
            for (int i = 0; i < PDM_SLOTS; ++i) {
                period(false);
                assert(board_feedback(&f) == ESP_OK && pdm_pair(plan, f.warm, f.cool));
                pulses += (side ? f.warm : f.cool) != 0;
                assert(abs((int)(pulses * PDM_SLOTS) - (int)(n * (i + 1))) < PDM_SLOTS);
            }
            assert(pulses == n && !f.pdm.mismatches && !f.pdm.late);
        }
    }
    assert(f.pdm.cycles == 480 && f.pdm.pulses == 240 && f.pdm.pad_checks >= 480);
    LEDC.timer_group[0].timer[0].value.timer_cnt = 8100;
    period(false);
    LEDC.timer_group[0].timer[0].value.timer_cnt = 0;
    period(false);
    assert(board_feedback(&f) == ESP_OK && f.pdm.late == 1);
    assert(board_set_pwm(8192, 0) == ESP_ERR_INVALID_STATE);
    assert(board_set_pwm(215, 127) == ESP_OK && !LEDC.int_ena.lstimer0_ovf);
    assert(board_feedback(&f) == ESP_OK && !f.pdm.plan.density && f.cool == 127);
    assert(board_set_pdm(plan) == ESP_OK && board_off() == ESP_OK);
    assert(!LEDC.int_ena.lstimer0_ovf && !level[6] && !duty[0] && !duty[1]);
    puts("PASS two channels x 15 densities, late IRQ, handoff, peak guard and shutdown");
}
#endif

int main(int argc, char **argv)
{
    assert(argc == 2);
    fault = argv[1];
    bool high;
    assert(board_read_en(&high) == ESP_ERR_INVALID_STATE);
    assert(board_release_en() == ESP_ERR_INVALID_STATE);
    assert(board_set_pwm(0, 0) == ESP_ERR_INVALID_STATE);
    esp_err_t err = board_init();
    if (err != ESP_OK) {
        assert(injected && !pulling);
        check_safe_gpio();
        assert(board_release_en() == ESP_ERR_INVALID_STATE);
        assert(board_set_pwm(BENCH_MIN_COUNTS, 0) == ESP_ERR_INVALID_STATE);
        return 0;
    }
    assert(inputs && !pulling && !plain_gpio[7] && !plain_gpio[10]);
    assert(board_init() == ESP_ERR_INVALID_STATE);
    assert(board_read_en(NULL) == ESP_ERR_INVALID_ARG);
    assert(board_read_en(&high) == ESP_OK && !high);
    assert(board_set_pwm(BENCH_MIN_COUNTS, 0) == ESP_ERR_INVALID_STATE);
    check_buttons();
#ifndef XH_LOAD_BENCH
    if (!strncmp(fault, "task_", 5) || !strncmp(fault, "isr_", 4) || !strncmp(fault, "mute_", 5)) {
        check_snapshot();
        return 0;
    }
    if (!strcmp(fault, "density") || !strcmp(fault, "stalled") || !strcmp(fault, "mismatch") ||
        !strcmp(fault, "pad_cool") || !strcmp(fault, "pad_warm")) {
        check_density();
        return 0;
    }
#endif
    assert(board_keys() == 0);
    level[1] = 0;
    assert(board_keys() == WHEEL_MIDDLE);
    level[9] = 0;
    assert(board_keys() == (WHEEL_MIDDLE | BOARD_BOOT));
    level[1] = level[9] = 1;
    level[2] = 0;
    assert(board_keys() == WHEEL_LEFT);
    level[2] = 1;
    level[0] = 0;
    assert(board_keys() == WHEEL_RIGHT);
    level[0] = 1;
    allow_release = true;
    if (!strcmp(fault, "set_duty") || !strcmp(fault, "update_duty") || !strcmp(fault, "off")) {
        assert(board_release_en() == ESP_OK);
        err = board_set_pwm(BENCH_MIN_COUNTS, BENCH_MIN_COUNTS);
        if (err == ESP_OK) err = board_off();
        assert(injected && err != ESP_OK && !pulling);
        check_safe_gpio();
        assert(board_release_en() == ESP_ERR_INVALID_STATE);
        return 0;
    }
    if (!strcmp(fault, "fixture")) {
        assert(board_set_pwm(0, 0) == ESP_OK);
        duty[1] = 1;
        assert(board_release_en() == ESP_ERR_INVALID_STATE && !level[6]);
        duty[1] = 0;
        q1_low = true;
        assert(board_release_en() == ESP_OK && board_read_en(&high) == ESP_OK && !high);
        assert(board_set_pwm(0, BENCH_MIN_COUNTS) == ESP_ERR_INVALID_STATE && !level[6]);
        q1_low = false;
        assert(board_set_pwm(BENCH_MIN_COUNTS, BENCH_MIN_COUNTS) == ESP_ERR_INVALID_STATE);
    }
    err = board_release_en();
    if (err == ESP_OK) {
        assert(pulling && level[6]);
        assert(board_set_pwm(1, 0) == ESP_ERR_INVALID_ARG);
        assert(board_set_pwm(0, BENCH_MAX_TOTAL + 1) == ESP_ERR_INVALID_ARG);
        assert(board_set_pwm(410, BENCH_MAX_TOTAL - 409) == ESP_ERR_INVALID_ARG);
#ifndef XH_LOAD_BENCH
        assert(BENCH_MIN_COUNTS == 82 && BENCH_MAX_TOTAL == 8192);
        board_feedback_t f;
        assert(board_set_pwm(8193, 0) == ESP_ERR_INVALID_ARG);
        assert(board_set_pwm(8192, 0) == ESP_OK);
        assert(board_feedback(&f) == ESP_OK && f.warm == 8192 && !f.cool);
        assert(board_set_pwm(8110, 82) == ESP_ERR_INVALID_STATE);
        assert(board_set_pwm(8110, 0) == ESP_OK);
        assert(board_set_pwm(8110, 82) == ESP_OK);
        assert(board_set_pwm(0, 8192) == ESP_ERR_INVALID_STATE);
        assert(board_set_pwm(0, 82) == ESP_OK);
        assert(board_set_pwm(0, 8192) == ESP_OK && phase == 0);
        assert(board_feedback(&f) == ESP_OK && !f.warm && f.cool == 8192);
        assert(board_set_pwm(0, 0) == ESP_OK);
#else
        assert(BENCH_MIN_COUNTS == 163 && BENCH_MAX_TOTAL == 819);
#endif
        assert(board_set_pwm(BENCH_MIN_COUNTS - 1, BENCH_MIN_COUNTS) == ESP_ERR_INVALID_ARG);
        assert(board_set_pwm(BENCH_MIN_COUNTS, BENCH_MIN_COUNTS - 1) == ESP_ERR_INVALID_ARG);
        assert(board_set_pwm(BENCH_MIN_COUNTS, BENCH_MIN_COUNTS) == ESP_OK);
        assert(board_set_pwm(0, BENCH_MAX_TOTAL) == ESP_ERR_INVALID_STATE);
        assert(board_set_pwm(0, 0) == ESP_OK);
        assert(board_set_pwm(0, BENCH_MAX_TOTAL) == ESP_OK);
        err = board_off();
    }
    assert(!pulling && !level[6] && !duty[0] && !duty[1]);
    if (strcmp(fault, "fixture")) {
        assert(injected && err != ESP_OK);
        check_safe_gpio();
    } else assert(err == ESP_OK);
    return 0;
}

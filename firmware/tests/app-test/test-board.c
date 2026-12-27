// Link the virtual board to the same PD policy, lamp controller and mixer as on the C3.
#include <assert.h>
#include <stdio.h>
#include "app-test-input.h"
#include "ch224q.h"
#include "lamp-control.h"
#include "pdm.h"

static bool guarded;
bool sample_guard_start(void) { assert(!guarded); guarded = true; return true; }
bool sample_guard_refresh(void) { return guarded; }
bool sample_guard_stop(void) { assert(guarded); guarded = false; return true; }

static void console(void)
{
    test_line_t line = {0};
    const char bytes[] = "not XHT pair\nXHT st\0op\nXHT \rpair\n"
        "XHT 1234567890123456789012345678901234567890123456789012345678901234XHT reset\n"
        "XHT status\r\nXHT key right 2000\n";
    unsigned lines = 0;
    for (size_t i = 0; i < sizeof(bytes) - 1; ++i) {
        const char *value = test_feed(&line, bytes[i]);
        if (value) assert(!strcmp(value, lines++ ? "key right 2000" : "status"));
    }
    assert(lines == 2);
    unsigned ms;
    assert(test_wheel("left 80", &ms) == WHEEL_LEFT && ms == 80);
    assert(test_wheel("middle 160", &ms) == WHEEL_MIDDLE && ms == 160);
    assert(test_wheel("right 8000", &ms) == WHEEL_RIGHT && ms == 8000);
    assert(!test_wheel("middle 79", &ms) && !test_wheel("right 00001", &ms));
    assert(!test_wheel("sw1 12000", &ms) && !test_wheel("left 200ms", &ms));
    assert(!test_wheel("left -1", &ms) && !test_wheel("right 4294967396", &ms));
}

static void output(void)
{
    board_feedback_t r;
    assert(board_init() == ESP_OK);
    assert(board_set_pwm(300, 0) == ESP_ERR_INVALID_STATE);
    assert(board_release_en() == ESP_OK && board_release_en() == ESP_ERR_INVALID_STATE);
    assert(board_set_pwm(1, 200) == ESP_ERR_INVALID_ARG);
    assert(board_set_pwm(0, 8193) == ESP_ERR_INVALID_ARG);
    assert(board_set_pwm(4000, 4193) == ESP_ERR_INVALID_ARG);
    assert(board_set_pwm(8192, 0) == ESP_OK);
    assert(board_set_pwm(0, 8192) == ESP_ERR_INVALID_STATE);
    assert(board_set_pwm(0, 0) == ESP_OK);
    assert(board_set_pdm((pdm_plan_t){0}) == ESP_ERR_INVALID_ARG);
    pdm_plan_t plan = {.total = 512, .weak_warm = true, .density = 5};
    assert(board_set_pdm(plan) == ESP_OK);
    unsigned pulses = 0;
    for (int i = 0; i < PDM_SLOTS; ++i) {
        assert(board_feedback(&r) == ESP_OK && pdm_pair(plan, r.warm, r.cool));
        if (r.warm) ++pulses;
    }
    assert(pulses == plan.density && pulses == r.pdm.pulses);
    assert(board_off() == ESP_OK && board_feedback(&r) == ESP_OK);
    assert(!r.en && !r.warm && !r.cool && !r.pdm.plan.density);
}

static pd_status_t negotiate(const char *profile, pd_state_t expected, unsigned mv, unsigned ma)
{
    assert(app_test_select(profile));
    pd_machine_t machine = {0};
    for (int now = 100; now <= 1900; now += 100) {
        pd_sample_t sample;
        bool ok = ch224q_sample(&sample) == ESP_OK;
        uint16_t request = pd_step(&machine, ok ? &sample : NULL, now);
        if (request) pd_write_result(&machine, ch224q_request(request) == ESP_OK, now);
    }
    const pd_status_t status = machine.status;
    assert(status.state == expected && status.requested_mv == mv && status.available_ma == ma);
    if (expected == PD_INFERRED) assert(status.inferred_mv == mv && status.attempts == 1);
    return status;
}

static void lamp(const char *name, unsigned mv, unsigned ma, unsigned budget)
{
    pd_status_t pd = negotiate(name, PD_INFERRED, mv, ma);
    power_control_t ctl = {0};
    lamp_control_t control = {0};
    lamp_input_t input = {.full_mw = 36000, .idle_mw = 1000, .min_pct = 1, .max_pct = 100};
    light_target_t target = {.brightness_pct = 100, .cct_k = 2700};
    power_report_t *p = &ctl.report;
    assert(board_off() == ESP_OK);
    for (int now = 2000; now <= 6000; now += POWER_TICK_MS) {
        pd.sampled_ms = now;
        target.on = now >= 4000;
        lamp_control_step(&control, &ctl, &pd, target, input, SAMPLE_NORMAL, now);
        assert(p->state != POWER_BOARD_FAULT && p->warm + p->cool <= p->sample_pwm_cap);
    }
    assert(p->sample_budget_mw == budget);
    if (budget) {
        assert(guarded && p->feedback.en && p->warm == lamp_pwm_cap(input, budget) && !p->cool);
        assert((p->limit.reason == POWER_LAMP_INPUT_LIMITED) == (budget < input.full_mw));
        app_test_fault();
        pd.sampled_ms = 6010;
        assert(!lamp_control_step(&control, &ctl, &pd, target, input, SAMPLE_NORMAL, 6010));
        assert(p->state == POWER_BOARD_FAULT && !guarded && !p->warm && !p->cool);
    } else assert(power_output_off(p) && !guarded);
}

int main(void)
{
    console();
    output();
    assert(!strcmp(app_test_profile(), "15") && !app_test_select("48"));
    lamp("15", 15000, 3000, 40500);
    lamp("12", 12000, 2500, 27000);
    lamp("low", 12000, 1500, 16200);
    lamp("20", 20000, 3000, 54000);
    lamp("9", 9000, 2000, 0);
    lamp("5", 5000, 1000, 0);
    negotiate("none", PD_NO_LINK, 0, 0);
    negotiate("io", PD_IO_ERROR, 0, 0);
    negotiate("bad", PD_BAD_CAPS, 0, 1000);
    negotiate("over", PD_OVER_LIMIT, 15000, 3500);
    assert(app_test_select("12") && ch224q_request(15000) == ESP_ERR_INVALID_STATE);
    puts("PASS App test UART framing, wheel durations, PD profiles, lamp admission, PWM/PDM and faults");
}

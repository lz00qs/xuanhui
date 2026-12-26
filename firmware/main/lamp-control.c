#include <string.h>
#include "lamp-control.h"
#include "pdm.h"

_Static_assert(XH_LAMP_CURVE_BASE_COUNTS >= 2 * BENCH_MIN_COUNTS &&
               XH_LAMP_CURVE_BASE_COUNTS < BENCH_MAX_TOTAL, "Invalid lamp brightness range");

enum {
    SOURCE_STABLE_MS = 1500, SAMPLE_MAX_AGE_MS = 300, SAMPLE_MAX_TICK_MS = 80,
    BOOST_SETTLE_MS = 500, REFRESH_MS = 100, PD_RESUME_MS = 5000,
};

bool lamp_control_web_ready(const power_report_t *p, const wheel_t *keys,
                          xh_operation_t owner, int64_t now)
{
    return owner == XH_NORMAL && !p->ota_generation && p->reset.phase == RESET_READY &&
           !keys->raw && !keys->report.active && !keys->report.blocked &&
           !p->wheel.intent.on && power_output_off(p) &&
           p->sample_source_ready && p->sample_pwm_cap >= BENCH_MIN_COUNTS &&
           p->updated_ms > 0 && now >= p->updated_ms && now - p->updated_ms <= SAMPLE_MAX_TICK_MS &&
           p->pd_sample_ms > 0 && now >= p->pd_sample_ms && now - p->pd_sample_ms < SAMPLE_MAX_AGE_MS;
}

// Prototype admission only. The acknowledged fixed request and 0x50 do
// not measure VBUS, especially when multiple voltages share a current.
static uint32_t requested_offer_mw(const pd_status_t *pd, int64_t now)
{
    const pd_caps_t *caps = &pd->caps;
    if ((pd->state != PD_AMBIGUOUS && pd->state != PD_UNPROVEN && pd->state != PD_INFERRED) ||
        pd->sampled_ms <= 0 || pd->sampled_ms > now || now - pd->sampled_ms >= SAMPLE_MAX_AGE_MS ||
        (pd->raw.address != 0x22 && pd->raw.address != 0x23) ||
        (pd->raw.protocol & PD_PROTOCOL_MASK) != PD_ACTIVE ||
        !pd->available_ma || pd->available_ma > PD_LIMIT_MA ||
        pd->raw.current_50ma * 50U != pd->available_ma ||
        !caps->best || caps->best > caps->count || caps->count > PD_MAX_OBJECTS ||
        caps->outside_spr_guarantee) return 0;

    pd_pdo_t p = caps->objects[caps->best - 1];
    if (p.filter != PDO_ELIGIBLE || pd_voltage_code(p.mv) < 0 ||
        p.mv != pd->requested_mv || (pd->inferred_mv && pd->inferred_mv != p.mv) ||
        !p.ma || p.ma > PD_LIMIT_MA || !pd_current_matches(p.ma, pd->available_ma)) return 0;
    // A rounded register value must never promote a sub-threshold PDO.
    if (pd->available_ma < p.ma) p.ma = pd->available_ma;
    return pd_mw(p);
}

static power_request_t frame(power_control_t *ctl, light_target_t target, bool ready, int64_t now)
{
    power_report_t *p = &ctl->report;
    ctl->light.range = (light_range_t){.base = XH_LAMP_CURVE_BASE_COUNTS, .ceiling = BENCH_MAX_TOTAL};
    power_request_t req = light_tick(&ctl->light, target, now, ready, BENCH_MIN_COUNTS,
                                     BENCH_MIN_COUNTS, p->warm + p->cool);
    p->light = ctl->light.frame;
    return req;
}

// Temporary indicator admission only. Reserve 1 W for idle draw and budget
// the whole 10% duty envelope before allowing an unconfigured fixture.
static uint16_t hint_cap(lamp_input_t input, uint32_t budget)
{
#ifdef XH_DEV_BOARD
    (void)input;
    (void)budget;
    return 0;
#else
    if (!lamp_input_valid(input)) return 0;
    if (!input.full_mw) {
        input.full_mw = 36000;
        input.idle_mw = 1000;
        if (budget < input.idle_mw + (input.full_mw - input.idle_mw) * SW1_HINT_PCT / 100)
            return 0;
    }
    unsigned cap = lamp_pwm_cap(input, budget);
    unsigned ceiling = POWER_PERIOD * SW1_HINT_PCT / 100;
    return cap < ceiling ? cap : ceiling;
#endif
}

static power_request_t hint_frame(power_report_t *p, float pct)
{
    if (!(pct >= 0 && pct <= SW1_HINT_PCT)) pct = 0;
    power_request_t req = light_mix_range(&light_curve, pct, LIGHT_DEFAULT_K,
        BENCH_MIN_COUNTS, BENCH_MIN_COUNTS,
        (light_range_t){.base = XH_LAMP_CURVE_BASE_COUNTS, .ceiling = BENCH_MAX_TOTAL});
    p->light = (light_frame_t){.target = p->wheel.intent, .level_pct = pct,
        .cct_k = LIGHT_DEFAULT_K, .warm = req.warm, .cool = req.cool};
    return req;
}

static bool shutdown_output(power_control_t *ctl, light_target_t t, int64_t now, bool fault)
{
    power_report_t *p = &ctl->report;
    if ((p->released || !p->feedback_valid || p->feedback.en || p->feedback.warm ||
         p->feedback.cool) && board_off() != ESP_OK) fault = true;
    if (p->released && !sample_guard_stop()) fault = true;
    p->released = false;
    p->warm = p->cool = 0;
    p->request = (power_request_t){0};
    p->state = fault ? POWER_BOARD_FAULT : POWER_IDLE;
    light_change(&t, LIGHT_POWER, 0);
    frame(ctl, t, false, now);
    return !fault;
}

// Entering or leaving a single colour near the cap can require an entire
// minimum pulse of headroom. Recheck the reduction early, never bypass it.
bool lamp_control_latch_pending(const power_report_t *p)
{
    return p->state == POWER_RAMP &&
           (p->limit.reason == POWER_SAMPLE_ACTIVE || p->limit.reason == POWER_LAMP_INPUT_LIMITED) &&
           (!p->warm || !p->cool) && (p->warm < p->limit.warm || p->cool < p->limit.cool);
}

bool lamp_control_step(lamp_control_t *s, power_control_t *ctl, const pd_status_t *pd,
                     light_target_t target, lamp_input_t input, lamp_control_mode_t mode, int64_t now)
{
    power_report_t *p = &ctl->report;
    bool paused = s->ota_paused;
    bool hint = mode == SAMPLE_HINT, was_hint = s->indicating;
    s->indicating = hint;
    if (!hint) s->hint_failed = false;
    s->ota_paused = mode == SAMPLE_OTA_PAUSE;
    bool stop = mode == SAMPLE_STOP || (s->ota_paused && !paused && !p->released && target.on) ||
                (was_hint != hint && p->released) || s->hint_failed;
    bool late = now < p->updated_ms || now - p->updated_ms > SAMPLE_MAX_TICK_MS;
    bool latch_check = lamp_control_latch_pending(p);
    int64_t elapsed = now - p->updated_ms;
    p->updated_ms = now;
    p->pd_sample_ms = pd->sampled_ms;
    p->pd_state = pd->state;
    p->sample_offer_mw = requested_offer_mw(pd, now);
    // The low rails remain available for maintenance. The lamp's boost
    // output was designed around the 12, 15 and 20 V fixed input rails.
    p->sample_budget_mw = pd->requested_mv >= 12000 ?
                         p->sample_offer_mw * (100 - POWER_HEADROOM_PCT) / 100 : 0;
    p->sample_pwm_cap = hint ? hint_cap(input, p->sample_budget_mw) :
                               lamp_pwm_cap(input, p->sample_budget_mw);
    p->sample_source_ready = false;
    p->feedback_valid = board_feedback(&p->feedback) == ESP_OK;
    p->limit = (power_limit_t){.reason = POWER_OFF};
    pdm_plan_t plan = p->feedback.pdm.plan;
    pdm_plan_t expected = pdm_plan(p->warm, p->cool);
    bool matches = plan.density ?
        plan.density == expected.density && plan.weak_warm == expected.weak_warm &&
        plan.total == expected.total && pdm_pair(plan, p->feedback.warm, p->feedback.cool) :
        !expected.density && p->feedback.warm == p->warm && p->feedback.cool == p->cool;
    if (!p->feedback_valid || p->state == POWER_BOARD_FAULT || !matches ||
        (!p->released && p->feedback.en)) {
        s->resume_until = 0;
        return shutdown_output(ctl, target, now, true);
    }

    bool valid = p->sample_pwm_cap >= BENCH_MIN_COUNTS;
    bool lamp_changed = input.full_mw != s->lamp_input.full_mw || input.idle_mw != s->lamp_input.idle_mw ||
                        input.min_pct != s->lamp_input.min_pct || input.max_pct != s->lamp_input.max_pct;
    s->lamp_input = input;
    bool renegotiating = pd->state == PD_REQUESTING || (p->sample_offer_mw &&
        (s->requested_mv != pd->requested_mv || s->source.current_50ma != pd->raw.current_50ma));
    bool changed = !valid || !s->tracking || late || s->evidence != pd->state ||
                   s->requested_mv != pd->requested_mv ||
                   memcmp(&pd->raw, &s->source, sizeof(s->source));
    // Never enqueue a new Web ON behind a PD change between POST and this
    // tick. Existing lit targets keep their bounded renegotiation window.
    if (mode == SAMPLE_WEB_START && (changed || paused || lamp_changed ||
                                    now - s->stable_since < SOURCE_STABLE_MS)) stop = true;
    if (stop || late || paused || s->ota_paused || lamp_changed || !target.on || hint) s->resume_until = 0;
    else if (p->released && renegotiating && !s->resume_until) s->resume_until = now + PD_RESUME_MS;
    if (changed) {
        s->tracking = valid;
        s->stable_since = now;
        s->source = pd->raw;
        s->requested_mv = pd->requested_mv;
        s->evidence = pd->state;
    }
    bool tripped = (p->released && (changed || lamp_changed || !p->feedback.en)) ||
                   (paused && target.on && changed);
    if (hint && was_hint && tripped) s->hint_failed = true;
    if (!valid || stop || tripped) {
        if (!input.full_mw) p->limit.reason = POWER_LAMP_INPUT_UNSET;
        else if (!valid || tripped) p->limit.reason = POWER_SAMPLE_SOURCE;
        bool ok = shutdown_output(ctl, target, now, false);
        return ok && ((!target.on && !tripped && !stop) || s->resume_until > now);
    }
    // Suspend the output target without discarding a lit user's intent.
    // A PD change, EN fault or BOOT press still clears that intent above.
    if (s->ota_paused) target.on = false;
    p->sample_source_ready = now - s->stable_since >= SOURCE_STABLE_MS;
    if (latch_check) {
        ++p->latch_checks;
        if (elapsed > p->latch_max_ms) p->latch_max_ms = (unsigned)elapsed;
    }
    unsigned w = p->feedback.warm, c = p->feedback.cool;
    if (w && (!p->min_warm || w < p->min_warm)) p->min_warm = w;
    if (c && (!p->min_cool || c < p->min_cool)) p->min_cool = c;
    if (w + c > p->peak_total) p->peak_total = w + c;
    if (!p->released) {
        frame(ctl, target, false, now);
        p->state = POWER_IDLE;
        if (!target.on && !hint) return true;
        if (s->resume_until && s->resume_until <= now) {
            s->resume_until = 0;
            return false;
        }
        if (!p->sample_source_ready) {
            p->limit.reason = POWER_SAMPLE_STABLE;
            p->state = POWER_WAIT;
            return true;
        }
        if (!sample_guard_start()) return shutdown_output(ctl, target, now, true);
        s->resume_until = 0;
        p->released = true;
        if (board_release_en() != ESP_OK) return shutdown_output(ctl, target, now, true);
        s->enabled_at = s->guard_ms = now;
        p->state = POWER_STARTING;
        p->limit.reason = POWER_SAMPLE_STABLE;
        return true;
    }
    if (now - s->guard_ms >= REFRESH_MS) {
        if (!sample_guard_refresh()) return shutdown_output(ctl, target, now, true);
        s->guard_ms = now;
    }
    if (!hint && !target.on && !p->warm && !p->cool && !p->light.fading)
        return shutdown_output(ctl, target, now, false);
    if (now - s->enabled_at < BOOST_SETTLE_MS) {
        frame(ctl, target, false, now);
        p->limit.reason = POWER_SAMPLE_STABLE;
        return true;
    }
    // On normal OFF, let the zero command latch and verify it next tick
    // before pulling EN low. Trips above cut both immediately.
    power_request_t req = hint ? hint_frame(p, s->hint_pct) : frame(ctl, target, true, now);
    if (!power_bench_output(p, req)) return shutdown_output(ctl, target, now, true);
    p->limit.reason = req.warm + req.cool > p->sample_pwm_cap ?
                      POWER_LAMP_INPUT_LIMITED : POWER_SAMPLE_ACTIVE;
    return true;
}

#include "power_control.h"
#ifdef HUB_SW2_SAMPLE
#include "pdm.h"
#endif

_Static_assert(POWER_PERIOD == BOARD_PWM_PERIOD, "LEDC period mismatch");

static void stop(power_control_t *c, power_state_t state)
{
    power_report_t *r = &c->report;
    if ((r->released || r->feedback.en || r->feedback.warm || r->feedback.cool ||
         !r->feedback_valid) && board_off() != ESP_OK)
        state = POWER_BOARD_FAULT;
    r->released = false;
    r->warm = r->cool = r->commanded_mw = c->rise_ceiling = 0;
    r->state = state;
}

bool power_off_confirmed(const power_report_t *r, int64_t sample_ms)
{
    // Match the *current* negotiation. A zero command may still be awaiting
    // a timer boundary, so require actual register readback as well.
    return r->pd_state == PD_REQUESTING && r->pd_sample_ms == sample_ms &&
           power_output_off(r);
}

bool power_output_off(const power_report_t *r)
{
    return r->state == POWER_IDLE && r->feedback_valid && !r->released &&
           !r->warm && !r->cool && !r->feedback.en && !r->feedback.warm && !r->feedback.cool;
}

static void lost_en(power_control_t *c, int64_t now)
{
    stop(c, POWER_EN_LOST);
    c->retry_after = now + (POWER_RETRY_MS << c->retries);
    if (c->retries < POWER_MAX_BACKOFF) ++c->retries;
}

// LEDC channels need not latch on the same PWM cycle. Check the worst
// transient pairing, allowing simultaneous changes only with headroom.
static uint16_t growth_room(const power_limit_t *l, bool warm, unsigned other)
{
    const power_profile_t *m = &l->model;
    uint64_t budget = (uint64_t)l->led_mw * POWER_PERIOD;
    uint64_t used = (uint64_t)other * (warm ? m->cool_full_mw : m->warm_full_mw);
    unsigned cost = warm ? m->warm_full_mw : m->cool_full_mw;
    if (!cost || used >= budget || other >= POWER_PERIOD) return 0;
    uint64_t room = (budget - used) / cost;
    return room < POWER_PERIOD - other ? room : POWER_PERIOD - other;
}

static void drive(power_control_t *c, bool hold_increases, bool follow_curve)
{
    power_report_t *r = &c->report;
    const power_limit_t *l = &r->limit;
    uint16_t target_w = l->warm, target_c = l->cool;
    if (hold_increases) {
        if (target_w > r->warm) target_w = r->warm;
        if (target_c > r->cool) target_c = r->cool;
        if (!target_w && !target_c) {
            stop(c, POWER_WAIT);
            return;
        }
    }
    uint16_t peak = target_w > target_c ? target_w : target_c;
    // A virtual ceiling can pass through sub-minimum pulses while the
    // physical channel stays at zero. Do not round a pulse up to start it.
    unsigned next = follow_curve ? peak : c->rise_ceiling + POWER_SLEW_COUNTS;
    c->rise_ceiling = next < peak ? next : peak;
    uint16_t w = (uint32_t)target_w * c->rise_ceiling / peak;
    uint16_t b = (uint32_t)target_c * c->rise_ceiling / peak;
    if (w < l->model.warm_min) w = 0;
    if (b < l->model.cool_min) b = 0;
    if (w < r->warm && b > r->cool) {
        uint16_t room = follow_curve ? growth_room(l, false, r->warm) : r->cool;
        if (room < r->cool) room = r->cool; // Reduction required this cycle.
        if (b > room) b = room < l->model.cool_min ? 0 : room;
    } else if (b < r->cool && w > r->warm) {
        uint16_t room = follow_curve ? growth_room(l, true, r->cool) : r->warm;
        if (room < r->warm) room = r->warm;
        if (w > room) w = room < l->model.warm_min ? 0 : room;
    }
    if (!power_check_pair(l, w, b, &r->commanded_mw)) {
        stop(c, POWER_BOARD_FAULT);
        return;
    }
    if ((w != r->warm || b != r->cool) && board_set_pwm(w, b) != ESP_OK) {
        bool high;
        if (board_read_en(&high) == ESP_OK && !high) lost_en(c, r->updated_ms);
        else stop(c, POWER_BOARD_FAULT);
        return;
    }
    r->warm = w;
    r->cool = b;
    r->state = w == l->warm && b == l->cool ? POWER_RUNNING : POWER_RAMP;
    if (hold_increases) r->state = POWER_WAIT;
}

static void transition(power_control_t *c, const power_config_t *cfg, const pd_status_t *pd,
                       power_request_t req, int64_t now, bool preview, bool follow_curve)
{
    power_report_t *r = &c->report;
    power_limit_t l = power_limit(cfg, pd, req, now);
    bool rail_changed = r->limit.model.nominal_mv != l.model.nominal_mv ||
                        r->limit.model.safe_mv != l.model.safe_mv ||
                        r->pd_state != pd->state;
    bool changed = rail_changed || r->limit.cap_ma != l.cap_ma || r->limit.led_mw != l.led_mw;
    bool missed = now < r->updated_ms || now - r->updated_ms >= PD_STALE_MS;
    r->request = req;
    r->updated_ms = now;
    r->pd_sample_ms = pd->sampled_ms;
    r->pd_state = pd->state;
    r->limit = l;
    r->feedback_valid = board_feedback(&r->feedback) == ESP_OK;
    if (!r->feedback_valid || r->state == POWER_BOARD_FAULT ||
        (!r->released && r->feedback.en) ||
        r->feedback.warm != r->warm || r->feedback.cool != r->cool) {
        stop(c, POWER_BOARD_FAULT);
        return;
    }
    if (changed || missed) c->stable_after = now + POWER_STABLE_MS;
    if (r->released && !r->feedback.en) {
        lost_en(c, now);
        return;
    }
    if (!(l.warm || l.cool)) {
        // For an ordinary fade-out, confirm a full zero-duty register sample
        // on the next tick before sinking EN. Faults cut power immediately.
        if (follow_curve && !req.on && l.reason == POWER_OFF && r->released &&
            !rail_changed && !missed && (r->warm || r->cool)) {
            if (board_set_pwm(0, 0) != ESP_OK) {
                stop(c, POWER_BOARD_FAULT);
                return;
            }
            r->warm = r->cool = r->commanded_mw = c->rise_ceiling = 0;
            r->state = POWER_RAMP;
            return;
        }
        stop(c, POWER_IDLE);
        return;
    }
    if (now < c->retry_after) {
        stop(c, POWER_BACKOFF);
        return;
    }
    if (rail_changed || missed || (!r->released && now < c->stable_after)) {
        stop(c, POWER_WAIT);
        return;
    }
    if (!r->released) {
        if (board_release_en() != ESP_OK) {
            stop(c, POWER_BOARD_FAULT);
            return;
        }
        r->released = true;
        c->released_at = now;
        r->state = POWER_STARTING;
        return;
    }
    if (now - c->released_at < l.model.boost_settle_ms) return;
    if (preview) {
        // Hold the rail between indication pulses without leaving DIM high.
        if ((r->warm || r->cool) && board_set_pwm(0, 0) != ESP_OK) {
            stop(c, POWER_BOARD_FAULT);
            return;
        }
        r->warm = r->cool = r->commanded_mw = c->rise_ceiling = 0;
        r->state = POWER_RAMP;
        return;
    }
    if (now - c->released_at >= POWER_HEALTHY_MS) c->retries = 0;
    // Asymmetric hysteresis: a lower ceiling applies now, a higher one
    // must survive the stability interval. PD renegotiation always stops.
    drive(c, now < c->stable_after, follow_curve);
}

void power_step(power_control_t *c, const power_config_t *cfg, const pd_status_t *pd,
                power_request_t req, int64_t now)
{
    transition(c, cfg, pd, req, now, false, false);
}

void power_light_step(power_control_t *c, const power_config_t *cfg, const pd_status_t *pd,
                      light_target_t target, int64_t now)
{
    power_report_t *r = &c->report;
    power_profile_t m = power_limit(cfg, pd, (power_request_t){0}, now).model;
    bool ready = r->released && r->state != POWER_STARTING && m.verified;
    power_request_t req = light_tick(&c->light, target, now, ready, m.warm_min,
                                     m.cool_min, r->warm + r->cool);
    // Test the destination against the real budget before releasing EN.
    // A zero first frame must never dispatch the preview duty to the LEDs.
    bool preview = target.on && !req.on;
    if (preview)
        req = light_mix(&light_curve, target.brightness_pct, target.cct_k, m.warm_min, m.cool_min);
    bool follow = c->light.frame.fading || r->light.fading;
    transition(c, cfg, pd, req, now, preview, follow);
    if (!r->released) light_tick(&c->light, target, now, false, 0, 0, 0);
    r->light = c->light.frame;
}

void power_hint_step(power_control_t *c, const power_config_t *cfg, const pd_status_t *pd,
                     light_target_t intent, bool pulse, int64_t now)
{
    // A short dip when lit, a low-level pulse when dark. Leave the user
    // frame untouched. The normal rail, EN and budget checks still apply.
    power_profile_t m = power_limit(cfg, pd, (power_request_t){0}, now).model;
    power_request_t req = light_mix(&light_curve, intent.on ? intent.brightness_pct : SW1_HINT_PCT,
                                    intent.cct_k, m.warm_min, m.cool_min);
    transition(c, cfg, pd, req, now, intent.on == pulse, false);
}

#ifdef HUB_8S_OUTPUT
// Both 8S builds check partial latches against their respective caps.
// No fabricated mW estimates or calibrated profiles.
bool power_bench_output(power_report_t *r, power_request_t req)
{
    if (!r->released || !r->feedback_valid || !r->feedback.en) return false;
    unsigned sum = req.warm + req.cool;
    if (sum > POWER_PERIOD || (!req.on && sum)) return false;
#ifdef HUB_SW2_SAMPLE
    unsigned cap = r->sample_pwm_cap;
#else
    unsigned cap = BENCH_MAX_TOTAL;
#endif
    if (!cap || cap > BENCH_MAX_TOTAL) return false;
    unsigned den = sum > cap ? sum : cap;
    unsigned w = req.warm * cap / den;
    unsigned b = req.cool * cap / den;
#ifdef HUB_SW2_SAMPLE
    pdm_plan_t plan = pdm_plan(w, b);
    pdm_plan_t prior = r->feedback.pdm.plan;
    unsigned old_w = prior.density ? pdm_peak(prior, true) : r->warm;
    unsigned old_c = prior.density ? pdm_peak(prior, false) : r->cool;
    if (plan.density) {
        r->request = req;
        r->limit = (power_limit_t){.reason = POWER_FIXTURE, .warm = w, .cool = b,
                                   .scale_ppm = (uint64_t)POWER_PPM * cap / den};
        if (pdm_peak(plan, true) + old_c > cap || pdm_peak(plan, false) + old_w > cap) {
            // Reduce an old high-duty frame before granting a density plan.
            unsigned room = cap > PDM_MAX_TOTAL ? cap - PDM_MAX_TOTAL : 0;
            w = old_w > room ? room : old_w;
            b = old_c > room ? room : old_c;
            if (w < BENCH_MIN_COUNTS) w = 0;
            if (b < BENCH_MIN_COUNTS) b = 0;
            if (board_set_pwm(w, b) != ESP_OK) return false;
            r->state = POWER_RAMP;
        } else {
            if ((w != r->warm || b != r->cool) && board_set_pdm(plan) != ESP_OK)
                return false;
            r->state = r->light.fading ? POWER_RAMP : POWER_RUNNING;
        }
        r->warm = w;
        r->cool = b;
        return true;
    }
#else
    unsigned old_w = r->warm, old_c = r->cool;
#endif
    if (w < BENCH_MIN_COUNTS) w = 0;
    if (b < BENCH_MIN_COUNTS) b = 0;
    r->request = req;
    r->limit = (power_limit_t){.reason = POWER_FIXTURE, .warm = w, .cool = b,
        .scale_ppm = (w || b) ? (uint64_t)POWER_PPM * cap / den : 0};
    // Latches can straddle a PWM boundary. Use the space freed by the
    // *previous* reduction each tick. Freezing the rising channel until
    // the target stops changing causes a deep dip during a long CCT sweep.
    if (w + old_c > cap) w = old_c < cap ? cap - old_c : 0;
    if (b + old_w > cap) b = old_w < cap ? cap - old_w : 0;
    if (w < BENCH_MIN_COUNTS) w = 0;
    if (b < BENCH_MIN_COUNTS) b = 0;
    if (w + b > cap || w > r->limit.warm || b > r->limit.cool) return false;
    if ((w != r->warm || b != r->cool) && board_set_pwm(w, b) != ESP_OK) return false;
    r->warm = w;
    r->cool = b;
    r->state = r->light.fading || w != r->limit.warm || b != r->limit.cool ?
               POWER_RAMP : POWER_RUNNING;
    return true;
}
#endif

const char *power_state_name(power_state_t state)
{
    static const char *const names[] = {
        "idle", "stabilizing", "boost_start", "ramping", "running",
        "en_lost", "backoff", "board_fault",
    };
    return (unsigned)state < sizeof(names) / sizeof(names[0]) ? names[state] : "unknown";
}

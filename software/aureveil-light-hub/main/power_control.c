#include "power_control.h"

_Static_assert(POWER_PERIOD == BOARD_PWM_MAX + 1, "LEDC period mismatch");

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
           r->state == POWER_IDLE && r->feedback_valid && !r->released &&
           !r->feedback.en && !r->feedback.warm && !r->feedback.cool;
}

static void lost_en(power_control_t *c, int64_t now)
{
    stop(c, POWER_EN_LOST);
    c->retry_after = now + (POWER_RETRY_MS << c->retries);
    if (c->retries < POWER_MAX_BACKOFF) ++c->retries;
}

static void drive(power_control_t *c, bool hold_increases)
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
    unsigned next = c->rise_ceiling + POWER_SLEW_COUNTS;
    c->rise_ceiling = next < peak ? next : peak;
    uint16_t w = (uint32_t)target_w * c->rise_ceiling / peak;
    uint16_t b = (uint32_t)target_c * c->rise_ceiling / peak;
    if (w < l->model.warm_min) w = 0;
    if (b < l->model.cool_min) b = 0;
    // If one channel shrinks while the other grows, latch just the
    // reductions this cycle. Every intermediate combination is bounded.
    if (w < r->warm && b > r->cool) b = r->cool;
    if (b < r->cool && w > r->warm) w = r->warm;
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

void power_step(power_control_t *c, const power_config_t *cfg, const pd_status_t *pd,
                power_request_t req, int64_t now)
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
    if (now - c->released_at >= POWER_HEALTHY_MS) c->retries = 0;
    // Asymmetric hysteresis: a lower ceiling applies now, a higher one
    // must survive the stability interval. PD renegotiation always stops.
    drive(c, now < c->stable_after);
}

const char *power_state_name(power_state_t state)
{
    static const char *const names[] = {
        "idle", "stabilizing", "boost_start", "ramping", "running",
        "en_lost", "backoff", "board_fault",
    };
    return (unsigned)state < sizeof(names) / sizeof(names[0]) ? names[state] : "unknown";
}

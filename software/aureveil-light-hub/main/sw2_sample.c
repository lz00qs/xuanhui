#include <string.h>
#include "sw2_sample.h"

enum {
    SOURCE_STABLE_MS = 1500, SAMPLE_MAX_AGE_MS = 300, SAMPLE_MAX_TICK_MS = 80,
    BOOST_SETTLE_MS = 500, REFRESH_MS = 100,
};

// The six PDO words seen on this bench. A match restricts the prototype to
// the tested offer. It cannot identify a charger or measure its actual VBUS.
static bool source_ok(const pd_status_t *pd, int64_t now)
{
    static const uint8_t offer[] = {
        0x2c,0x91,0x81,0x08, 0x2c,0xd1,0x02,0x00, 0x2c,0xb1,0x04,0x00,
        0x2c,0x41,0x06,0x00, 0x3c,0x32,0xdc,0xc0, 0x3c,0x2d,0xa4,0xc1,
    };
    return (pd->state == PD_AMBIGUOUS || pd->state == PD_UNPROVEN || pd->state == PD_INFERRED) &&
           pd->sampled_ms > 0 && pd->sampled_ms <= now && now - pd->sampled_ms < SAMPLE_MAX_AGE_MS &&
           pd->raw.address == 0x22 && (pd->raw.protocol & PD_PROTOCOL_MASK) == PD_ACTIVE &&
           pd->requested_mv == 20000 && pd->available_ma == 3000 && pd->raw.current_50ma == 60 &&
           pd->caps.count == 6 && pd->caps.best == 4 && !pd->caps.outside_spr_guarantee &&
           !memcmp(pd->raw.caps + 2, offer, sizeof(offer));
}

static power_request_t frame(power_control_t *ctl, light_target_t target, bool ready, int64_t now)
{
    power_report_t *p = &ctl->report;
    ctl->light.ceiling = BENCH_MAX_TOTAL;
    power_request_t req = light_tick(&ctl->light, target, now, ready, BENCH_MIN_COUNTS,
                                     BENCH_MIN_COUNTS, p->warm + p->cool);
    p->light = ctl->light.frame;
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

bool sw2_sample_step(sw2_sample_t *s, power_control_t *ctl, const pd_status_t *pd,
                     light_target_t target, bool stop, int64_t now)
{
    power_report_t *p = &ctl->report;
    bool late = now < p->updated_ms || now - p->updated_ms > SAMPLE_MAX_TICK_MS;
    p->updated_ms = now;
    p->pd_sample_ms = pd->sampled_ms;
    p->pd_state = pd->state;
    p->feedback_valid = board_feedback(&p->feedback) == ESP_OK;
    p->limit = (power_limit_t){.reason = POWER_OFF};
    if (!p->feedback_valid || p->state == POWER_BOARD_FAULT ||
        p->feedback.warm != p->warm || p->feedback.cool != p->cool ||
        (!p->released && p->feedback.en))
        return shutdown_output(ctl, target, now, true);

    bool valid = source_ok(pd, now);
    bool changed = !valid || !s->tracking || late || s->evidence != pd->state ||
                   memcmp(&pd->raw, &s->source, sizeof(s->source));
    if (changed) {
        s->tracking = valid;
        s->stable_since = now;
        s->source = pd->raw;
        s->evidence = pd->state;
    }
    bool tripped = p->released && (changed || !p->feedback.en);
    if (!valid || stop || tripped) {
        if (!valid || tripped) p->limit.reason = POWER_SAMPLE_SOURCE;
        bool ok = shutdown_output(ctl, target, now, false);
        return ok && !target.on && !tripped && !stop;
    }
    if (!p->released) {
        frame(ctl, target, false, now);
        p->state = POWER_IDLE;
        if (!target.on) return true;
        if (now - s->stable_since < SOURCE_STABLE_MS) {
            p->limit.reason = POWER_SAMPLE_STABLE;
            p->state = POWER_WAIT;
            return true;
        }
        if (!sample_guard_start()) return shutdown_output(ctl, target, now, true);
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
    if (!target.on && !p->warm && !p->cool && !p->light.fading)
        return shutdown_output(ctl, target, now, false);
    if (now - s->enabled_at < BOOST_SETTLE_MS) {
        frame(ctl, target, false, now);
        p->limit.reason = POWER_SAMPLE_STABLE;
        return true;
    }
    // On normal OFF, let the zero command latch and verify it next tick
    // before pulling EN low. Trips above cut both immediately.
    power_request_t req = frame(ctl, target, true, now);
    if (!power_bench_output(p, req)) return shutdown_output(ctl, target, now, true);
    p->limit.reason = POWER_SAMPLE_ACTIVE;
    return true;
}

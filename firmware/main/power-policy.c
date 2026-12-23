#include "power-policy.h"

static uint32_t smaller(uint32_t a, uint32_t b) { return a < b ? a : b; }
static uint32_t larger(uint32_t a, uint32_t b) { return a > b ? a : b; }

bool lamp_input_valid(lamp_input_t input)
{
    input = lamp_input_defaults(input);
    return input.min_pct >= 1 && input.min_pct < input.max_pct && input.max_pct <= 100 &&
           input.full_mw <= LAMP_INPUT_MAX_MW &&
           (input.full_mw ? input.idle_mw < input.full_mw : !input.idle_mw);
}

uint16_t lamp_pwm_cap(lamp_input_t input, uint32_t budget_mw)
{
    if (!lamp_input_valid(input) || !input.full_mw || budget_mw <= input.idle_mw) return 0;
    if (budget_mw >= input.full_mw) return POWER_PERIOD;
    return (uint64_t)(budget_mw - input.idle_mw) * POWER_PERIOD / (input.full_mw - input.idle_mw);
}

static bool calibrated(const power_profile_t *p)
{
    return p->verified && p->safe_mv && p->safe_mv <= p->nominal_mv &&
           p->board_ma && p->efficiency_permille && p->efficiency_permille <= 1000 &&
           p->continuous_mw && p->system_mw && p->warm_full_mw && p->cool_full_mw &&
           p->warm_min && p->warm_min < POWER_PERIOD &&
           p->cool_min && p->cool_min < POWER_PERIOD && p->boost_settle_ms;
}

// A 3 A indication shared by 5/9/15/20 V does not establish 20 V. Include
// every plausible rail, even for fields whose worst case is at higher VIN.
static void merge(power_profile_t *a, const power_profile_t *b)
{
    if (!a->verified) {
        *a = *b;
        return;
    }
    a->safe_mv = smaller(a->safe_mv, b->safe_mv);
    a->board_ma = smaller(a->board_ma, b->board_ma);
    a->continuous_mw = smaller(a->continuous_mw, b->continuous_mw);
    a->efficiency_permille = smaller(a->efficiency_permille, b->efficiency_permille);
    a->system_mw = larger(a->system_mw, b->system_mw);
    a->warm_full_mw = larger(a->warm_full_mw, b->warm_full_mw);
    a->cool_full_mw = larger(a->cool_full_mw, b->cool_full_mw);
    a->warm_min = larger(a->warm_min, b->warm_min);
    a->cool_min = larger(a->cool_min, b->cool_min);
    a->boost_settle_ms = larger(a->boost_settle_ms, b->boost_settle_ms);
}

static power_reason_t supply(const power_config_t *cfg, const pd_status_t *s,
                             int64_t now, power_profile_t *model)
{
    if (!s || !s->raw.address) return POWER_NO_PD;
    if (s->sampled_ms < 0 || now < s->sampled_ms || now - s->sampled_ms >= PD_STALE_MS ||
        s->state == PD_STALE) return POWER_STALE;
    if (s->state == PD_OVER_LIMIT || s->available_ma > PD_LIMIT_MA) return POWER_OVER_CURRENT;
    if (!s->available_ma || (s->raw.protocol & PD_PROTOCOL_MASK) != PD_ACTIVE ||
        s->available_ma != s->raw.current_50ma * 50U) return POWER_NO_PD;
    if ((s->state != PD_INFERRED && s->state != PD_AMBIGUOUS) ||
        s->caps.outside_spr_guarantee || !s->floor_mv ||
        !s->caps.best || s->caps.best > s->caps.count || s->caps.count > PD_MAX_OBJECTS)
        return POWER_NO_FLOOR;
    const pd_pdo_t *best = &s->caps.objects[s->caps.best - 1];
    if (best->filter != PDO_ELIGIBLE || best->mv != s->requested_mv ||
        best->ma != s->available_ma) return POWER_NO_FLOOR;
    if (!cfg || !cfg->cable_ma) return POWER_UNCALIBRATED;
    unsigned matches = 0;
    for (unsigned i = 0; i < s->caps.count; ++i) {
        const pd_pdo_t *p = &s->caps.objects[i];
        // Same 50 mA ambiguity window as the CH224Q policy.
        if (!p->mv || p->ma + 50 <= s->available_ma || p->ma >= s->available_ma + 50) continue;
        int code = pd_voltage_code(p->mv);
        if (code < 0 || code >= POWER_PROFILE_COUNT || p->filter != PDO_ELIGIBLE ||
            p->ma > PD_LIMIT_MA || p->ma < s->available_ma || p->mv < s->floor_mv)
            return POWER_NO_FLOOR;
        const power_profile_t *row = &cfg->profiles[code];
        if (row->nominal_mv != p->mv || !calibrated(row)) return POWER_UNCALIBRATED;
        merge(model, row);
        ++matches;
    }
    if (!matches || model->nominal_mv != s->floor_mv ||
        (matches == 1 ? s->state != PD_INFERRED || s->inferred_mv != s->floor_mv
                      : s->state != PD_AMBIGUOUS || s->inferred_mv != 0))
        return POWER_NO_FLOOR;
    return POWER_OK;
}

static uint64_t weighted(const power_profile_t *p, uint16_t w, uint16_t c)
{
    return (uint64_t)p->warm_full_mw * w + (uint64_t)p->cool_full_mw * c;
}

bool power_check_pair(const power_limit_t *l, uint16_t w, uint16_t c, uint32_t *mw)
{
    *mw = 0;
    if (!w && !c) return true;
    const power_profile_t *p = &l->model;
    if (!p->verified || w > l->warm || c > l->cool || w >= POWER_PERIOD || c >= POWER_PERIOD ||
        w + c > POWER_PERIOD || (w && w < p->warm_min) || (c && c < p->cool_min))
        return false;
    uint64_t cost = weighted(p, w, c);
    if (cost > (uint64_t)l->led_mw * POWER_PERIOD) return false;
    *mw = (cost + POWER_PERIOD - 1) / POWER_PERIOD; // Round consumption up, allowance down.
    return true;
}

power_limit_t power_limit(const power_config_t *cfg, const pd_status_t *s,
                          power_request_t r, int64_t now)
{
    power_limit_t l = {0};
    power_profile_t p = {0};
    l.reason = supply(cfg, s, now, &p);
    if (l.reason != POWER_OK) return l;
    l.model = p;
    l.cap_ma = smaller(smaller(PD_LIMIT_MA, s->available_ma), smaller(cfg->cable_ma, p.board_ma));
    uint64_t allowed = (uint64_t)p.safe_mv * l.cap_ma * (100 - POWER_HEADROOM_PCT) / 100000;
    l.input_mw = smaller(allowed, p.continuous_mw);
    if (l.input_mw > p.system_mw)
        l.led_mw = (uint64_t)(l.input_mw - p.system_mw) * p.efficiency_permille / 1000;
    if (r.warm > POWER_PERIOD || r.cool > POWER_PERIOD || r.brightness_pct > 100 ||
        (r.on && (!r.brightness_pct || r.cct_k < 2700 || r.cct_k > 5000))) {
        l.reason = POWER_INVALID;
        return l;
    }
    if (!r.on || !(r.warm || r.cool)) {
        l.reason = POWER_OFF;
        return l;
    }
    uint64_t cost = weighted(&p, r.warm, r.cool);
    uint64_t rounded = (cost + POWER_PERIOD - 1) / POWER_PERIOD;
    if (rounded > UINT32_MAX) {
        l.reason = POWER_INVALID;
        return l;
    }
    l.need_mw = rounded;
    if (!l.led_mw) {
        l.reason = POWER_NO_BUDGET;
        return l;
    }
    // Choose a single exact rational gain before quantizing. No rounded mW
    // or telemetry ppm value is fed back into the limiter.
    uint64_t num = 1, den = 1, budget = (uint64_t)l.led_mw * POWER_PERIOD;
    if (cost > budget) {
        num = budget;
        den = cost;
        l.reason = POWER_LIMITED;
    }
    uint32_t sum = r.warm + r.cool;
    if (num * sum > den * POWER_PERIOD) {
        num = POWER_PERIOD;
        den = sum;
        l.reason = POWER_PHASE_LIMIT;
    }
    l.scale_ppm = num * POWER_PPM / den;
    l.warm = smaller(r.warm * num / den, POWER_PERIOD - 1);
    l.cool = smaller(r.cool * num / den, POWER_PERIOD - 1);
    if ((r.warm && l.warm < p.warm_min) || (r.cool && l.cool < p.cool_min)) {
        l.reason = POWER_MIN_PULSE;
        if (l.warm < p.warm_min) l.warm = 0;
        if (l.cool < p.cool_min) l.cool = 0;
        if (!l.warm && !l.cool) l.scale_ppm = 0;
    }
    if (!power_check_pair(&l, l.warm, l.cool, &l.output_mw))
        return (power_limit_t){.reason = POWER_INVALID};
    return l;
}

const char *power_reason_name(power_reason_t r)
{
    static const char *const names[] = {
        "ok", "off", "no_pd", "stale", "over_3a", "no_voltage_floor", "uncalibrated",
        "invalid", "no_budget", "power_limit", "phase_limit", "min_pulse", "fixture_count_cap",
        "sample_source_required", "sample_stabilizing", "sample_count_cap",
        "lamp_input_unset", "lamp_input_limit",
    };
    return (unsigned)r < sizeof(names) / sizeof(names[0]) ? names[r] : "invalid";
}

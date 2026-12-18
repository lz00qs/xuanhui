#include <math.h>
#include "light.h"

const light_curve_t light_curve = {
    .gamma = 2.2f, .warm_k = LIGHT_WARM_K, .cool_k = LIGHT_COOL_K,
    .warm_flux = 1.0f, .cool_flux = 1.0f,
};

bool light_change(light_target_t *t, light_op_t op, unsigned value)
{
    switch (op) {
    case LIGHT_POWER:
        if (value > 1) return false;
        t->on = value;
        if (!value) t->follow_cct = t->follow_pct = false;
        break;
    case LIGHT_TOGGLE:
        return light_change(t, LIGHT_POWER, !t->on);
    case LIGHT_BRIGHTNESS:
        if (value < 1 || value > 100) return false;
        t->brightness_pct = value;
        t->follow_pct = false;
        break;
    case LIGHT_CCT:
        if (value < LIGHT_WARM_K || value > LIGHT_COOL_K) return false;
        t->cct_k = value;
        t->follow_cct = false;
        break;
    default:
        return false;
    }
    return true;
}

bool light_adjust(light_target_t *t, light_op_t op, unsigned value)
{
    if (op != LIGHT_CCT && op != LIGHT_BRIGHTNESS) return false;
    if (!light_change(t, op, value)) return false;
    t->on = true;
    if (op == LIGHT_CCT) t->follow_cct = true;
    else t->follow_pct = true;
    return true;
}

// Reserve only the measured pulse floor. The limiter may still remove pulses.
static unsigned floor_counts(float k, unsigned w, unsigned c)
{
    if (k <= LIGHT_WARM_K) return w;
    if (k >= LIGHT_COOL_K) return c;
    return w + c;
}

static power_request_t mix(const light_curve_t *d, float pct, float k, unsigned wmin,
                           unsigned cmin, unsigned ceiling)
{
    power_request_t r = {0};
    if (!(pct > 0 && pct <= 100 && k >= LIGHT_WARM_K && k <= LIGHT_COOL_K) ||
        !(d->gamma > 0 && d->gamma <= 8 && d->warm_k > 0 && d->cool_k > d->warm_k &&
          d->warm_flux > 0 && d->cool_flux > 0) ||
        !wmin || !cmin || wmin >= POWER_PERIOD || cmin >= POWER_PERIOD) return r;
    float c = (1.0f / d->warm_k - 1.0f / k) / (1.0f / d->warm_k - 1.0f / d->cool_k);
    if (!isfinite(c)) return r;
    if (k <= LIGHT_WARM_K || c < 0) c = 0;
    if (k >= LIGHT_COOL_K || c > 1) c = 1;
    // Normalize the two calibrated luminous fluxes without increasing total duty.
    float wc = (1 - c) / d->warm_flux, cc = c / d->cool_flux;
    float share = cc / (wc + cc);
    if (!(share >= 0 && share <= 1)) return r;
    unsigned base = floor_counts(k, wmin, cmin);
    if (base > POWER_PERIOD) return r;
    unsigned sum;
    if (ceiling) {
        // Interpolate in perceptual space between the two reliable pulse
        // floors and the combined ceiling. Keep the same total at both CCT
        // endpoints and use the whole slider, including its upper half.
        if (ceiling > POWER_PERIOD || ceiling < wmin + cmin) return r;
        float low = powf((float)(wmin + cmin) / ceiling, 1.0f / d->gamma);
        float level = low + (1 - low) * pct / 100.0f;
        sum = (unsigned)(ceiling * powf(level, d->gamma) + 0.5f);
    } else {
        float linear = powf(pct / 100.0f, d->gamma);
        sum = base + (unsigned)((POWER_PERIOD - base) * linear + 0.5f);
    }
    unsigned cold = (unsigned)(sum * share + 0.5f);
    if (share > 0 && share < 1) {
        // Project onto feasible pulse lengths while keeping the total unchanged.
        if (cold < cmin) cold = cmin;
        if (sum - cold < wmin) cold = sum - wmin;
    }
    r.on = true;
    r.brightness_pct = (uint16_t)ceilf(pct);
    r.cct_k = (uint16_t)(k + 0.5f);
    r.warm = sum - cold;
    r.cool = cold;
    return r;
}

power_request_t light_mix(const light_curve_t *d, float pct, float k, unsigned wmin, unsigned cmin)
{
    return mix(d, pct, k, wmin, cmin, 0);
}

bool light_same(light_target_t a, light_target_t b)
{
    return a.on == b.on && a.brightness_pct == b.brightness_pct && a.cct_k == b.cct_k;
}

bool light_patch(light_target_t *t, light_patch_t patch)
{
    light_target_t next = *t;
    if (!patch.set_on && !patch.brightness && !patch.cct_k) return false;
    if (patch.brightness && patch.brightness != t->brightness_pct &&
        !light_change(&next, LIGHT_BRIGHTNESS, patch.brightness)) return false;
    if (patch.cct_k && patch.cct_k != t->cct_k &&
        !light_change(&next, LIGHT_CCT, patch.cct_k)) return false;
    if (patch.set_on && patch.on != t->on) light_change(&next, LIGHT_POWER, patch.on);
    *t = next;
    return true;
}

power_request_t light_tick(light_control_t *ctx, light_target_t target, int64_t now,
                           bool ready, unsigned wmin, unsigned cmin, unsigned applied)
{
    light_frame_t *f = &ctx->frame;
    if (!ready || now < ctx->start_ms) {
        // Never spend the fade time waiting for PD, EN feedback or boost settling.
        *ctx = (light_control_t){.ceiling = ctx->ceiling,
                                 .frame = {.target = target, .cct_k = target.cct_k,
                                           .waiting = target.on}};
        return (power_request_t){0};
    }
    if (!f->cct_k) f->cct_k = target.cct_k;
    // Direct input supplies monotonic steps. Never restart a 180 ms
    // interpolation on every scan or leave queued colour after release.
    if (target.on && f->target.on && !f->waiting) {
        if (target.follow_cct) {
            f->target.cct_k = target.cct_k;
            f->cct_k = ctx->from_k = target.cct_k;
        }
        if (target.follow_pct) f->target.brightness_pct = target.brightness_pct;
    }
    if (!target.on && !f->target.on) f->target = target; // Memory edits never prolong OFF.
    if (f->waiting || !light_same(target, f->target)) {
        bool was_on = f->target.on && !f->waiting;
        ctx->from_level = f->level_pct;
        ctx->from_k = f->cct_k;
        // A reversal under a power ceiling starts at the emitted level, so
        // fading out does not stay on a clipped plateau.
        if (!ctx->ceiling && applied < (unsigned)f->warm + f->cool) {
            unsigned base = floor_counts(f->cct_k, wmin, cmin);
            if (!applied) ctx->from_level = 0;
            else if (applied > base && base < POWER_PERIOD)
                ctx->from_level = 100 * powf((float)(applied - base) / (POWER_PERIOD - base),
                                              1.0f / light_curve.gamma);
            else ctx->from_level = fminf(ctx->from_level, 1.0f);
        }
        if (ctx->from_level == 0) ctx->from_k = target.cct_k;
        ctx->start_ms = now;
        ctx->duration_ms = !target.on ? LIGHT_OFF_MS : was_on ? LIGHT_ADJUST_MS : LIGHT_ON_MS;
        f->target = target;
        f->waiting = false;
    }
    float t = ctx->duration_ms ? (float)(now - ctx->start_ms) / ctx->duration_ms : 1;
    if (t > 1) t = 1;
    f->fading = t < 1;
    float end = target.on ? target.brightness_pct : 0;
    f->level_pct = t == 1 ? end : ctx->from_level + (end - ctx->from_level) * t;
    // Turning off preserves the current mix even if memory is edited mid-fade.
    float end_k = target.on ? target.cct_k : ctx->from_k;
    f->cct_k = t == 1 ? end_k : ctx->from_k + (end_k - ctx->from_k) * t;
    power_request_t r = mix(&light_curve, f->level_pct, f->cct_k, wmin, cmin, ctx->ceiling);
    f->target = target;
    f->warm = r.warm;
    f->cool = r.cool;
    return r;
}

bool light_selftest(void)
{
    light_control_t l = {0};
    light_target_t t = LIGHT_DEFAULT_TARGET;
    if (t.on || !light_change(&t, LIGHT_TOGGLE, 0)) return false;
    light_tick(&l, t, 0, false, 1, 1, 0);
    power_request_t start = light_tick(&l, t, 500, true, 1, 1, 0);
    power_request_t end = light_tick(&l, t, 500 + LIGHT_ON_MS, true, 1, 1, 0);
    power_request_t low = light_mix(&light_curve, 1, 2700, 3, 3);
    return !start.on && end.cool > end.warm && end.warm && end.cool + end.warm <= POWER_PERIOD &&
           low.warm >= 3 && !low.cool;
}

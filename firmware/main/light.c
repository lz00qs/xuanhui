#include <math.h>
#include "light.h"
#ifndef XH_LOAD_BENCH
#include "pdm.h"
#endif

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
        if (!value) {
            t->follow_cct = t->follow_pct = false;
            t->brightness_until_ms = 0;
        }
        break;
    case LIGHT_TOGGLE:
        return light_change(t, LIGHT_POWER, !t->on);
    case LIGHT_BRIGHTNESS:
        if (value < 1 || value > 100) return false;
        t->brightness_pct = value;
        t->follow_pct = false;
        t->brightness_until_ms = 0;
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

// Lamp dimming needs a minimum pulse on both lit channels.
// A hard clamp strands the mix at that minimum for up to seconds. Compress
// just the end regions, leaving the centre and pure endpoints unchanged.
static float sample_cool_counts(float share, unsigned sum, unsigned minimum)
{
    float half = 0.5f * sum;
    float width = fminf(half, 2.0f * minimum);
    float weak = fminf(share, 1.0f - share) * sum;
    if (weak >= width) return share * sum;
    float u = weak / width;
    // Join the unmodified region with slope 1. At low levels the regions
    // meet at the midpoint, so spread the few remaining counts more evenly.
    float span = width - minimum;
    float bend = 0.5f * span / minimum;
    weak = minimum + span * u * (1.0f - bend * (1.0f - u * u));
    return share < 0.5f ? weak : sum - weak;
}

power_request_t light_mix_range(const light_curve_t *d, float pct, float k, unsigned wmin,
                                unsigned cmin, light_range_t range)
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
    unsigned sum;
    if (range.ceiling || range.base) {
        // Preserve the total at every level, including pure colours. Pulse
        // requirements constrain the split, not the brightness curve.
        if (range.ceiling > POWER_PERIOD || range.base >= range.ceiling ||
            range.base < wmin + cmin) return r;
        float low = powf((float)range.base / range.ceiling, 1.0f / d->gamma);
        float level = low + (1 - low) * pct / 100.0f;
        sum = (unsigned)(range.ceiling * powf(level, d->gamma) + 0.5f);
    } else {
        unsigned base = floor_counts(k, wmin, cmin);
        if (base > POWER_PERIOD) return r;
        float linear = powf(pct / 100.0f, d->gamma);
        sum = base + (unsigned)((POWER_PERIOD - base) * linear + 0.5f);
    }
    float counts = sum * share;
    if (range.ceiling && wmin == cmin && share > 0 && share < 1)
        counts = sample_cool_counts(share, sum, cmin);
    unsigned cold = (unsigned)(counts + 0.5f);
#ifndef XH_LOAD_BENCH
    if (range.ceiling && wmin == BENCH_MIN_COUNTS && cmin == wmin &&
        sum <= PDM_MAX_TOTAL && sum >= 2 * wmin) {
        // Restore the uncompressed mix at low levels. Blend back into the
        // established high-power curve before we run out of latch headroom.
        float blend = fmaxf(0, 2.0f * sum / PDM_MAX_TOTAL - 1.0f);
        counts = share * sum + blend * (counts - share * sum);
        float weak = fminf(counts, sum - counts);
        if (weak < wmin) {
            unsigned density = (unsigned)(weak * PDM_SLOTS / wmin + 0.5f);
            unsigned mean = pdm_mean(density);
            cold = share < 0.5f ? mean : sum - mean;
        } else cold = (unsigned)(counts + 0.5f);
    } else
#endif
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
    return light_mix_range(d, pct, k, wmin, cmin, (light_range_t){0});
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

// Follow the moving endpoint in perceptual space. Use the time since the
// previous frame even on a repeat boundary, so no tick is wasted restarting
// a ramp. The independent ON fade can still finish while the key is held.
static float track_brightness(light_control_t *ctx, light_target_t target, int64_t now)
{
    float pct = target.brightness_pct;
    if (target.on && target.follow_pct && target.brightness_until_ms > now &&
        ctx->frame.target.on && !ctx->frame.waiting && ctx->tracked_ms <= now) {
        float progress = (float)(now - ctx->tracked_ms) /
                         (float)(target.brightness_until_ms - ctx->tracked_ms);
        pct = ctx->tracked_pct + (pct - ctx->tracked_pct) * progress;
    }
    ctx->tracked_ms = now;
    ctx->tracked_pct = pct;
    return pct;
}

power_request_t light_tick(light_control_t *ctx, light_target_t target, int64_t now,
                           bool ready, unsigned wmin, unsigned cmin, unsigned applied)
{
    light_frame_t *f = &ctx->frame;
    if (!ready || now < ctx->start_ms) {
        // Never spend the fade time waiting for PD, EN feedback or boost settling.
        *ctx = (light_control_t){.range = ctx->range,
                                 .frame = {.target = target, .cct_k = target.cct_k,
                                           .waiting = target.on}};
        return (power_request_t){0};
    }
    if (!f->cct_k) f->cct_k = target.cct_k;
    float pct = track_brightness(ctx, target, now);
    // Never restart a 180 ms interpolation on every scan or leave queued
    // colour after release.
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
        if (!ctx->range.ceiling && applied < (unsigned)f->warm + f->cool) {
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
    f->fading = t < 1 || (target.on && pct != target.brightness_pct);
    float end = target.on ? pct : 0;
    f->level_pct = t == 1 ? end : ctx->from_level + (end - ctx->from_level) * t;
    // Turning off preserves the current mix even if memory is edited mid-fade.
    float end_k = target.on ? target.cct_k : ctx->from_k;
    f->cct_k = t == 1 ? end_k : ctx->from_k + (end_k - ctx->from_k) * t;
    power_request_t r = light_mix_range(&light_curve, f->level_pct, f->cct_k, wmin, cmin, ctx->range);
    f->target = target;
    f->warm = r.warm;
    f->cool = r.cool;
    return r;
}

bool light_selftest(void)
{
    light_control_t l = {0};
    light_target_t t = XH_LIGHT_DEFAULT_TARGET;
    if (t.on || !light_change(&t, LIGHT_TOGGLE, 0)) return false;
    light_tick(&l, t, 0, false, 1, 1, 0);
    power_request_t start = light_tick(&l, t, 500, true, 1, 1, 0);
    power_request_t end = light_tick(&l, t, 500 + LIGHT_ON_MS, true, 1, 1, 0);
    power_request_t low = light_mix(&light_curve, 1, 2700, 3, 3);
    return !start.on && end.cool > end.warm && end.warm && end.cool + end.warm <= POWER_PERIOD &&
           low.warm >= 3 && !low.cool;
}

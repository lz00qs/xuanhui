#include "homekit-policy.h"
#include <string.h>

bool homekit_field(homekit_write_t *w, unsigned field, int value)
{
    static const int lo[] = {0, 0, 200}, hi[] = {1, 100, 370};
    if (field >= HK_FIELDS || value < lo[field] || value > hi[field]) return false;
    if (w->present & (1u << field)) return w->values[field] == value;
    w->present |= 1u << field;
    w->values[field] = value;
    return true;
}

light_patch_t homekit_patch(const homekit_write_t *w)
{
    // Zero always means off, including a conflicting On=true in the same PUT.
    // Preserve the previous nonzero preset for the next ordinary On.
    bool zero = (w->present & (1u << HK_BRIGHTNESS)) && !w->values[HK_BRIGHTNESS];
    unsigned m = w->values[HK_TEMPERATURE];
    return (light_patch_t){
        .set_on = zero || (w->present & (1u << HK_ON)),
        .on = !zero && w->values[HK_ON],
        .brightness = w->values[HK_BRIGHTNESS],
        .cct_k = !m ? 0 : m == 370 ? LIGHT_WARM_K : (1000000 + m / 2) / m,
    };
}

int homekit_mired(unsigned k)
{
    if (k <= LIGHT_WARM_K) return 370;
    if (k >= LIGHT_COOL_K) return 200;
    return (1000000 + k / 2) / k;
}

static const char alphabet[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";

bool homekit_valid(const homekit_setup_t *s)
{
    if (s->code[10] || s->code[3] != '-' || s->code[6] != '-' || s->id[4]) return false;
    for (int i = 0; i < 4; ++i)
        if (!s->id[i] || !strchr(alphabet, s->id[i])) return false;
    char digits[9] = {0};
    unsigned n = 0;
    for (int i = 0; i < 10; ++i) {
        if (i == 3 || i == 6) continue;
        char c = s->code[i];
        if (c < '0' || c > '9') return false;
        digits[n++] = c;
    }
    // Reject descending/ascending runs (including wrap), repeated patterns
    // and common factory examples in addition to the HAP exclusions.
    return !strstr("01234567890123456", digits) && !strstr("98765432109876543", digits) &&
           memcmp(digits, digits + 4, 4) && strcmp(digits, "11122333") &&
           strcmp(digits, "03145154") && strcmp(digits, "12344321");
}

bool homekit_generate(homekit_setup_t *s, uint32_t (*random_word)(void))
{
    for (int attempt = 0; attempt < 32; ++attempt) {
        // Rejection sampling avoids modulo bias. Bound retries on RNG failure.
        uint32_t pin = random_word(), id = random_word();
        if (pin >= UINT32_MAX / 100000000 * 100000000 ||
            id >= UINT32_MAX / 1679616 * 1679616) continue;
        *s = (homekit_setup_t){0};
        for (int i = 9; i >= 0; --i) {
            if (i == 3 || i == 6) s->code[i] = '-';
            else {
                s->code[i] = alphabet[pin % 10];
                pin /= 10;
            }
        }
        for (int i = 0; i < 4; ++i) {
            s->id[i] = alphabet[id % 36];
            id /= 36;
        }
        if (homekit_valid(s)) return true;
    }
    return false;
}

homekit_action_t homekit_action(bool started, bool failed, bool ready,
                                const char *published, const char *current)
{
    ready = ready && !failed && current[0];
    if (!started) return ready ? HK_START : HK_WAIT;
    if (!published[0]) return ready ? HK_PUBLISH : HK_WAIT;
    return ready && !strcmp(published, current) ? HK_SYNC : HK_WITHDRAW;
}

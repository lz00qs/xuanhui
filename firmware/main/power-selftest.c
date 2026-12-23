#include "power.h"

// Synthetic arithmetic check only. Never publish this source, configuration
// or request to the controller. No calls into the board driver.
bool power_selftest(power_limit_t *result)
{
    static const power_config_t example = {
        .cable_ma = 3000,
        .profiles = {[2] = {
            .nominal_mv = 12000, .safe_mv = 12000, .board_ma = 3000,
            .continuous_mw = 30000, .system_mw = 2000, .efficiency_permille = 800,
            .warm_full_mw = 30000, .cool_full_mw = 32000, .warm_min = 1, .cool_min = 1,
            .boost_settle_ms = 10, .verified = true,
        }},
    };
    pd_status_t pd = {
        .state = PD_INFERRED, .raw = {.address = 0x22, .protocol = PD_ACTIVE, .current_50ma = 40},
        .available_ma = 2000, .floor_mv = 12000, .inferred_mv = 12000, .requested_mv = 12000,
        .caps = {.count = 2, .best = 2, .objects = {
            {.mv = 5000, .ma = 3000}, {.mv = 12000, .ma = 2000},
        }},
    };
    power_request_t r = {.on = true, .brightness_pct = 100, .cct_k = 4000,
                         .warm = 4096, .cool = 4096};
    *result = power_limit(&example, &pd, r, 0);
    if (result->reason != POWER_LIMITED || result->input_mw != 21600 || result->led_mw != 15680 ||
        result->need_mw != 31000 || result->scale_ppm != 505806 ||
        result->warm != 2071 || result->cool != 2071 || result->output_mw != 15675) return false;
    power_limit_t expired = power_limit(&example, &pd, r, PD_STALE_MS);
    pd.available_ma = 3050;
    power_limit_t over = power_limit(&example, &pd, r, 0);
    return expired.reason == POWER_STALE && over.reason == POWER_OVER_CURRENT &&
           !(expired.warm || expired.cool || over.warm || over.cool);
}

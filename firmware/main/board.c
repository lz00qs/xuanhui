#include <stddef.h>
#include "board.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "esp_log.h"

// R4 holds GPIO5 / USB_SEL low. Leave it and USB D-/D+ (18/19) alone.
#define XH_BOOST_EN GPIO_NUM_6
#define XH_WARM_DIM XH_BOARD_WARM_DIM  // U5, 2700 K
#define XH_COOL_DIM XH_BOARD_COOL_DIM  // U6, 5000 K
#define XH_WARM_CHANNEL LEDC_CHANNEL_0
#define XH_COOL_CHANNEL LEDC_CHANNEL_1
#define XH_PWM_MODE LEDC_LOW_SPEED_MODE
#define XH_PWM_TIMER LEDC_TIMER_0
#define XH_DEBOUNCE_US 30000

_Static_assert(XH_BOARD_PWM_PERIOD == (1U << LEDC_TIMER_13_BIT), "PWM count range");
#ifdef XH_SW2_SAMPLE
#include "pdm-ledc.h"
static pdm_plan_t modulation;

static void end_modulation(void)
{
    if (modulation.density) pdm_ledc_stop();
    modulation = (pdm_plan_t){0};
}

static unsigned previous_peak(bool warm)
{
    return modulation.density ? pdm_peak(modulation, warm) :
           ledc_get_duty(XH_PWM_MODE, warm ? XH_WARM_CHANNEL : XH_COOL_CHANNEL);
}

// 8192 represents constant high only when the duty register has a spare bit.
#ifdef ESP_PLATFORM
#include "soc/soc_caps.h"
_Static_assert(LEDC_TIMER_13_BIT < SOC_LEDC_TIMER_BIT_WIDTH, "DC duty needs one extra bit");
#endif
#define XH_CHANNEL_LIMIT XH_BOARD_PWM_PERIOD
#else
#define XH_CHANNEL_LIMIT XH_BOARD_PWM_MAX
#endif

typedef struct {
    gpio_num_t pin;
    const char *name;
    bool raw_high, stable_high, armed;
    int64_t changed_us;
} button_t;

static button_t buttons[] = {
    // Product left is toward USB-C. The PCB net labels RightPush/LeftPush are reversed.
    {.pin = GPIO_NUM_2, .name = "SW2 left"},
    {.pin = GPIO_NUM_1, .name = "SW2 middle"},
    {.pin = GPIO_NUM_0, .name = "SW2 right"},
    {.pin = GPIO_NUM_9, .name = "SW1 BOOT"},
};
#define XH_BUTTON_COUNT (sizeof(buttons) / sizeof(buttons[0]))

static enum { UNINITIALIZED, OFF, EN_RELEASED, FAULT } output;
static bool en_configured;

static esp_err_t dim_low(gpio_num_t pin)
{
    // Select plain GPIO with a preloaded low latch, even after a partial LEDC setup.
    esp_err_t err = gpio_set_level(pin, 0);
    if (err == ESP_OK) err = gpio_set_direction(pin, GPIO_MODE_OUTPUT);
    if (err == ESP_OK) err = gpio_set_pull_mode(pin, GPIO_PULLDOWN_ONLY);
    return err;
}

static esp_err_t safe_gpio(void)
{
    // Never enable the output driver with a stale high latch. Q1 also drives EN.
    esp_err_t en = gpio_set_level(XH_BOOST_EN, 0);
    if (en == ESP_OK && !en_configured) {
        const gpio_config_t config = {
            .pin_bit_mask = 1ULL << XH_BOOST_EN,
            .mode = GPIO_MODE_INPUT_OUTPUT_OD,
        };
        en = gpio_config(&config);
        en_configured = en == ESP_OK;
    }
    // Attempt all three pins even if one failed.
#ifdef XH_8S_OUTPUT
    esp_err_t pull = gpio_pullup_dis(XH_BOOST_EN);
    if (en == ESP_OK) en = pull;
#endif
    esp_err_t warm = dim_low(XH_WARM_DIM);
    esp_err_t cool = dim_low(XH_COOL_DIM);
    if (en != ESP_OK) return en;
    if (gpio_get_level(XH_BOOST_EN)) return ESP_ERR_INVALID_STATE;
    return warm != ESP_OK ? warm : cool;
}

static esp_err_t fail_closed(esp_err_t cause)
{
#ifdef XH_SW2_SAMPLE
    end_modulation();
#endif
    output = FAULT;
    esp_err_t err = safe_gpio();
    if (err != ESP_OK) ESP_LOGE("xh_board", "Cannot confirm safe GPIO state: %s", esp_err_to_name(err));
    return cause;
}

static esp_err_t init_pwm(void)
{
    const ledc_timer_config_t timer = {
        .speed_mode = XH_PWM_MODE,
        .timer_num = XH_PWM_TIMER,
        .duty_resolution = LEDC_TIMER_13_BIT,
        .freq_hz = XH_BOARD_PWM_HZ,
        .clk_cfg = LEDC_USE_XTAL_CLK,
    };
    esp_err_t err = ledc_timer_config(&timer);
    if (err != ESP_OK) return err;
    if (ledc_get_freq(XH_PWM_MODE, XH_PWM_TIMER) != XH_BOARD_PWM_HZ) return ESP_ERR_INVALID_STATE;

    ledc_channel_config_t channel = {
        .speed_mode = XH_PWM_MODE, .timer_sel = XH_PWM_TIMER, .duty = 0, .hpoint = 0,
        .channel = XH_WARM_CHANNEL, .gpio_num = XH_WARM_DIM,
    };
    err = ledc_channel_config(&channel);
    if (err != ESP_OK) return err;
    channel.channel = XH_COOL_CHANNEL;
    channel.gpio_num = XH_COOL_DIM;
    return ledc_channel_config(&channel);
}

static bool pwm_zero(void)
{
    return ledc_get_duty(XH_PWM_MODE, XH_WARM_CHANNEL) == 0 &&
           ledc_get_duty(XH_PWM_MODE, XH_COOL_CHANNEL) == 0;
}

esp_err_t board_init(void)
{
    if (output != UNINITIALIZED) return ESP_ERR_INVALID_STATE;
    esp_err_t err = safe_gpio();
    if (err != ESP_OK) return fail_closed(err);
    err = init_pwm();
    if (err != ESP_OK) return fail_closed(err);
#ifdef XH_SW2_SAMPLE
    // Keep the LEDC output route. Enable only the input buffer for pad sampling.
    err = gpio_input_enable(XH_WARM_DIM);
    if (err == ESP_OK) err = gpio_input_enable(XH_COOL_DIM);
    if (err == ESP_OK) err = pdm_ledc_init();
    if (err != ESP_OK) return fail_closed(err);
#endif

    gpio_config_t inputs = {.mode = GPIO_MODE_INPUT, .pull_up_en = GPIO_PULLUP_ENABLE};
    for (size_t i = 0; i < XH_BUTTON_COUNT; ++i) inputs.pin_bit_mask |= 1ULL << buttons[i].pin;
    err = gpio_config(&inputs);
    if (err != ESP_OK) return fail_closed(err);
    if (!pwm_zero() || gpio_get_level(XH_BOOST_EN)) return fail_closed(ESP_ERR_INVALID_STATE);
    output = OFF;
    ESP_LOGI("xh_board", "EN=0, warm=0, cool=0, PWM=%d Hz", XH_BOARD_PWM_HZ);
    return ESP_OK;
}

esp_err_t board_read_en(bool *high)
{
    if (!high) return ESP_ERR_INVALID_ARG;
    if (!en_configured) return ESP_ERR_INVALID_STATE;
    *high = gpio_get_level(XH_BOOST_EN) != 0;
    return ESP_OK;
}

esp_err_t board_feedback(board_feedback_t *out)
{
    if (!out) return ESP_ERR_INVALID_ARG;
    if (output != OFF && output != EN_RELEASED) return ESP_ERR_INVALID_STATE;
#ifdef XH_SW2_SAMPLE
    if (!pdm_ledc_read(out)) return fail_closed(ESP_ERR_INVALID_STATE);
    if (out->pdm.plan.density) return board_read_en(&out->en);
#endif
    out->warm = ledc_get_duty(XH_PWM_MODE, XH_WARM_CHANNEL);
    out->cool = ledc_get_duty(XH_PWM_MODE, XH_COOL_CHANNEL);
    if (out->warm > XH_CHANNEL_LIMIT || out->cool > XH_CHANNEL_LIMIT ||
        out->warm + out->cool > XH_BOARD_PWM_PERIOD ||
        (out->cool && ledc_get_hpoint(XH_PWM_MODE, XH_COOL_CHANNEL) !=
                      (int)(XH_BOARD_PWM_PERIOD - out->cool)))
        return fail_closed(ESP_ERR_INVALID_STATE);
    return board_read_en(&out->en);
}

esp_err_t board_release_en(void)
{
    // Duty changes latch on the next PWM cycle. Do not re-enable into a stale pulse.
    if (output != OFF || !pwm_zero()) return ESP_ERR_INVALID_STATE;
#ifdef XH_8S_OUTPUT
    // R1 is absent on the test fixture. Q1 must still be able to clamp EN.
    if (gpio_pullup_en(XH_BOOST_EN) != ESP_OK) return fail_closed(ESP_FAIL);
#endif
    esp_err_t err = gpio_set_level(XH_BOOST_EN, 1);  // High impedance in open-drain mode.
    if (err != ESP_OK) return fail_closed(err);
    output = EN_RELEASED;
    return ESP_OK;
}

static esp_err_t write_pwm(uint32_t warm, uint32_t cool)
{
    if (output != OFF && output != EN_RELEASED) return ESP_ERR_INVALID_STATE;
#ifdef XH_SW2_SAMPLE
    end_modulation();
#endif
    esp_err_t err = ledc_set_duty(XH_PWM_MODE, XH_WARM_CHANNEL, warm);
    // Warm starts at zero. Anchor cool at the far end of the same period.
    uint32_t phase = cool ? XH_BOARD_PWM_PERIOD - cool : 0;
    if (err == ESP_OK) err = ledc_set_duty_with_hpoint(XH_PWM_MODE, XH_COOL_CHANNEL, cool, phase);
    if (err == ESP_OK) err = ledc_update_duty(XH_PWM_MODE, XH_WARM_CHANNEL);
    if (err == ESP_OK) err = ledc_update_duty(XH_PWM_MODE, XH_COOL_CHANNEL);
    return err == ESP_OK ? ESP_OK : fail_closed(err);
}

esp_err_t board_off(void)
{
    esp_err_t err = write_pwm(0, 0);
    if (err != ESP_OK) return err;
    err = gpio_set_level(XH_BOOST_EN, 0);
    if (err != ESP_OK) return fail_closed(err);
#ifdef XH_8S_OUTPUT
    if (gpio_pullup_dis(XH_BOOST_EN) != ESP_OK) return fail_closed(ESP_FAIL);
#endif
    if (gpio_get_level(XH_BOOST_EN)) return fail_closed(ESP_ERR_INVALID_STATE);
    output = OFF;
    return ESP_OK;
}

#ifdef XH_SW2_SAMPLE
esp_err_t board_set_pdm(pdm_plan_t plan)
{
    if (!pdm_valid(plan)) return ESP_ERR_INVALID_ARG;
    if (output != EN_RELEASED) return ESP_ERR_INVALID_STATE;
    if (!gpio_get_level(XH_BOOST_EN)) {
        esp_err_t err = board_off();
        return err == ESP_OK ? ESP_ERR_INVALID_STATE : err;
    }
    if (pdm_peak(plan, true) + previous_peak(false) > BENCH_MAX_TOTAL ||
        pdm_peak(plan, false) + previous_peak(true) > BENCH_MAX_TOTAL)
        return ESP_ERR_INVALID_STATE;
    pdm_ledc_start(plan);
    modulation = plan;
    return ESP_OK;
}
#endif

esp_err_t board_set_pwm(uint32_t warm, uint32_t cool)
{
#ifdef XH_8S_OUTPUT
    // Even a partial latch must respect the total fixture ceiling.
    const uint32_t ceiling = BENCH_MAX_TOTAL;
    if ((warm && warm < BENCH_MIN_COUNTS) || (cool && cool < BENCH_MIN_COUNTS))
        return ESP_ERR_INVALID_ARG;
#else
    const uint32_t ceiling = XH_BOARD_PWM_PERIOD;
#endif
    if (warm > XH_CHANNEL_LIMIT || cool > XH_CHANNEL_LIMIT || warm + cool > ceiling)
        return ESP_ERR_INVALID_ARG;
    if (warm || cool) {
        if (output != EN_RELEASED) return ESP_ERR_INVALID_STATE;
        if (!gpio_get_level(XH_BOOST_EN)) {
            esp_err_t err = board_off();
            return err == ESP_OK ? ESP_ERR_INVALID_STATE : err;
        }
        // LEDC channels can latch on different cycles. Shrink the old pair
        // before a crossfade grows the opposite channel.
#ifdef XH_SW2_SAMPLE
        if (warm + previous_peak(false) > ceiling || cool + previous_peak(true) > ceiling)
#else
        if (warm + ledc_get_duty(XH_PWM_MODE, XH_COOL_CHANNEL) > ceiling ||
            cool + ledc_get_duty(XH_PWM_MODE, XH_WARM_CHANNEL) > ceiling)
#endif
            return ESP_ERR_INVALID_STATE;
    }
    return write_pwm(warm, cool);
}

unsigned board_keys(void)
{
    unsigned mask = 0;
    for (size_t i = 0; i < XH_BUTTON_COUNT; ++i)
        if (!gpio_get_level(buttons[i].pin)) mask |= 1U << i;
    return mask;
}

void board_scan_buttons(int64_t now_us)
{
    for (size_t i = 0; i < XH_BUTTON_COUNT; ++i) {
        button_t *button = &buttons[i];
        bool high = gpio_get_level(button->pin) != 0;
        if (high != button->raw_high) {
            button->raw_high = high;
            button->changed_us = now_us;
        }
        if (high == button->stable_high || now_us - button->changed_us < XH_DEBOUNCE_US)
            continue;
        button->stable_high = high;
        // Start unarmed, as if held. Consume the first debounced release silently.
        if (!button->armed) {
            button->armed = true;
            continue;
        }
        ESP_LOGI("xh_board", "%s GPIO%d %s", button->name, (int)button->pin,
                 high ? "released" : "pressed");
    }
}

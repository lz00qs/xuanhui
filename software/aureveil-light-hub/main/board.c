#include <stddef.h>
#include "board.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "esp_log.h"

// R4 holds GPIO5 / USB_SEL low. Leave it and USB D-/D+ (18/19) alone.
#define BOOST_EN GPIO_NUM_6
#define WARM_DIM GPIO_NUM_10  // U5, 2700 K
#define COOL_DIM GPIO_NUM_7   // U6, 5000 K
#define WARM_CHANNEL LEDC_CHANNEL_0
#define COOL_CHANNEL LEDC_CHANNEL_1
#define PWM_MODE LEDC_LOW_SPEED_MODE
#define PWM_TIMER LEDC_TIMER_0
#define PWM_HZ 2000
#define DEBOUNCE_US 30000

_Static_assert(BOARD_PWM_MAX == (1U << LEDC_TIMER_13_BIT) - 1U, "PWM count range");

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
#define BUTTON_COUNT (sizeof(buttons) / sizeof(buttons[0]))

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
    esp_err_t en = gpio_set_level(BOOST_EN, 0);
    if (en == ESP_OK && !en_configured) {
        const gpio_config_t config = {
            .pin_bit_mask = 1ULL << BOOST_EN,
            .mode = GPIO_MODE_INPUT_OUTPUT_OD,
        };
        en = gpio_config(&config);
        en_configured = en == ESP_OK;
    }
    // Attempt all three pins even if one failed.
#ifdef HUB_8S_OUTPUT
    esp_err_t pull = gpio_pullup_dis(BOOST_EN);
    if (en == ESP_OK) en = pull;
#endif
    esp_err_t warm = dim_low(WARM_DIM);
    esp_err_t cool = dim_low(COOL_DIM);
    if (en != ESP_OK) return en;
    if (gpio_get_level(BOOST_EN)) return ESP_ERR_INVALID_STATE;
    return warm != ESP_OK ? warm : cool;
}

static esp_err_t fail_closed(esp_err_t cause)
{
    output = FAULT;
    esp_err_t err = safe_gpio();
    if (err != ESP_OK) ESP_LOGE("board", "Cannot confirm safe GPIO state: %s", esp_err_to_name(err));
    return cause;
}

static esp_err_t init_pwm(void)
{
    const ledc_timer_config_t timer = {
        .speed_mode = PWM_MODE,
        .timer_num = PWM_TIMER,
        .duty_resolution = LEDC_TIMER_13_BIT,
        .freq_hz = PWM_HZ,
        .clk_cfg = LEDC_USE_XTAL_CLK,
    };
    esp_err_t err = ledc_timer_config(&timer);
    if (err != ESP_OK) return err;
    if (ledc_get_freq(PWM_MODE, PWM_TIMER) != PWM_HZ) return ESP_ERR_INVALID_STATE;

    ledc_channel_config_t channel = {
        .speed_mode = PWM_MODE, .timer_sel = PWM_TIMER, .duty = 0, .hpoint = 0,
        .channel = WARM_CHANNEL, .gpio_num = WARM_DIM,
    };
    err = ledc_channel_config(&channel);
    if (err != ESP_OK) return err;
    channel.channel = COOL_CHANNEL;
    channel.gpio_num = COOL_DIM;
    return ledc_channel_config(&channel);
}

static bool pwm_zero(void)
{
    return ledc_get_duty(PWM_MODE, WARM_CHANNEL) == 0 &&
           ledc_get_duty(PWM_MODE, COOL_CHANNEL) == 0;
}

esp_err_t board_init(void)
{
    if (output != UNINITIALIZED) return ESP_ERR_INVALID_STATE;
    esp_err_t err = safe_gpio();
    if (err != ESP_OK) return fail_closed(err);
    err = init_pwm();
    if (err != ESP_OK) return fail_closed(err);

    gpio_config_t inputs = {.mode = GPIO_MODE_INPUT, .pull_up_en = GPIO_PULLUP_ENABLE};
    for (size_t i = 0; i < BUTTON_COUNT; ++i) inputs.pin_bit_mask |= 1ULL << buttons[i].pin;
    err = gpio_config(&inputs);
    if (err != ESP_OK) return fail_closed(err);
    if (!pwm_zero() || gpio_get_level(BOOST_EN)) return fail_closed(ESP_ERR_INVALID_STATE);
    output = OFF;
    ESP_LOGI("board", "EN=0, warm=0, cool=0, PWM=%d Hz", PWM_HZ);
    return ESP_OK;
}

esp_err_t board_read_en(bool *high)
{
    if (!high) return ESP_ERR_INVALID_ARG;
    if (!en_configured) return ESP_ERR_INVALID_STATE;
    *high = gpio_get_level(BOOST_EN) != 0;
    return ESP_OK;
}

esp_err_t board_feedback(board_feedback_t *out)
{
    if (!out) return ESP_ERR_INVALID_ARG;
    if (output != OFF && output != EN_RELEASED) return ESP_ERR_INVALID_STATE;
    out->warm = ledc_get_duty(PWM_MODE, WARM_CHANNEL);
    out->cool = ledc_get_duty(PWM_MODE, COOL_CHANNEL);
    if (out->warm > BOARD_PWM_MAX || out->cool > BOARD_PWM_MAX ||
        out->warm + out->cool > BOARD_PWM_MAX + 1 ||
        (out->cool && ledc_get_hpoint(PWM_MODE, COOL_CHANNEL) !=
                      (int)(BOARD_PWM_MAX + 1 - out->cool)))
        return fail_closed(ESP_ERR_INVALID_STATE);
    return board_read_en(&out->en);
}

esp_err_t board_release_en(void)
{
    // Duty changes latch on the next PWM cycle. Do not re-enable into a stale pulse.
    if (output != OFF || !pwm_zero()) return ESP_ERR_INVALID_STATE;
#ifdef HUB_8S_OUTPUT
    // R1 is absent on the test fixture. Q1 must still be able to clamp EN.
    if (gpio_pullup_en(BOOST_EN) != ESP_OK) return fail_closed(ESP_FAIL);
#endif
    esp_err_t err = gpio_set_level(BOOST_EN, 1);  // High impedance in open-drain mode.
    if (err != ESP_OK) return fail_closed(err);
    output = EN_RELEASED;
    return ESP_OK;
}

static esp_err_t write_pwm(uint32_t warm, uint32_t cool)
{
    if (output != OFF && output != EN_RELEASED) return ESP_ERR_INVALID_STATE;
    esp_err_t err = ledc_set_duty(PWM_MODE, WARM_CHANNEL, warm);
    // Warm starts at zero. Anchor cool at the far end of the same period.
    uint32_t phase = cool ? BOARD_PWM_MAX + 1 - cool : 0;
    if (err == ESP_OK) err = ledc_set_duty_with_hpoint(PWM_MODE, COOL_CHANNEL, cool, phase);
    if (err == ESP_OK) err = ledc_update_duty(PWM_MODE, WARM_CHANNEL);
    if (err == ESP_OK) err = ledc_update_duty(PWM_MODE, COOL_CHANNEL);
    return err == ESP_OK ? ESP_OK : fail_closed(err);
}

esp_err_t board_off(void)
{
    esp_err_t err = write_pwm(0, 0);
    if (err != ESP_OK) return err;
    err = gpio_set_level(BOOST_EN, 0);
    if (err != ESP_OK) return fail_closed(err);
#ifdef HUB_8S_OUTPUT
    if (gpio_pullup_dis(BOOST_EN) != ESP_OK) return fail_closed(ESP_FAIL);
#endif
    if (gpio_get_level(BOOST_EN)) return fail_closed(ESP_ERR_INVALID_STATE);
    output = OFF;
    return ESP_OK;
}

esp_err_t board_set_pwm(uint32_t warm, uint32_t cool)
{
#ifdef HUB_8S_OUTPUT
    // Even a partial latch must respect the total fixture ceiling.
    const uint32_t ceiling = BENCH_MAX_TOTAL;
    if ((warm && warm < BENCH_MIN_COUNTS) || (cool && cool < BENCH_MIN_COUNTS))
        return ESP_ERR_INVALID_ARG;
#else
    const uint32_t ceiling = BOARD_PWM_MAX + 1;
#endif
    if (warm > BOARD_PWM_MAX || cool > BOARD_PWM_MAX || warm + cool > ceiling)
        return ESP_ERR_INVALID_ARG;
    if (warm || cool) {
        if (output != EN_RELEASED) return ESP_ERR_INVALID_STATE;
        if (!gpio_get_level(BOOST_EN)) {
            esp_err_t err = board_off();
            return err == ESP_OK ? ESP_ERR_INVALID_STATE : err;
        }
        // LEDC channels can latch on different cycles. Shrink the old pair
        // before a crossfade grows the opposite channel.
        if (warm + ledc_get_duty(PWM_MODE, COOL_CHANNEL) > ceiling ||
            cool + ledc_get_duty(PWM_MODE, WARM_CHANNEL) > ceiling)
            return ESP_ERR_INVALID_STATE;
    }
    return write_pwm(warm, cool);
}

unsigned board_keys(void)
{
    unsigned mask = 0;
    for (size_t i = 0; i < BUTTON_COUNT; ++i)
        if (!gpio_get_level(buttons[i].pin)) mask |= 1U << i;
    return mask;
}

void board_scan_buttons(int64_t now_us)
{
    for (size_t i = 0; i < BUTTON_COUNT; ++i) {
        button_t *button = &buttons[i];
        bool high = gpio_get_level(button->pin) != 0;
        if (high != button->raw_high) {
            button->raw_high = high;
            button->changed_us = now_us;
        }
        if (high == button->stable_high || now_us - button->changed_us < DEBOUNCE_US)
            continue;
        button->stable_high = high;
        // Start unarmed, as if held. Consume the first debounced release silently.
        if (!button->armed) {
            button->armed = true;
            continue;
        }
        ESP_LOGI("board", "%s GPIO%d %s", button->name, (int)button->pin,
                 high ? "released" : "pressed");
    }
}

#pragma once
#include <stdint.h>
typedef struct {
    struct {
        struct {
            struct { uint32_t val; } duty;
            struct { uint32_t duty_read; } duty_rd;
            struct { uint32_t duty_start; } conf1;
            struct { uint32_t low_speed_update, sig_out_en; } conf0;
            struct { uint32_t hpoint; } hpoint;
        } channel[2];
    } channel_group[1];
    struct {
        struct { struct { uint32_t timer_cnt; } value; } timer[1];
    } timer_group[1];
    struct { uint32_t lstimer0_ovf; } int_ena;
    struct { uint32_t val; } int_clr;
} ledc_dev_t;
extern ledc_dev_t LEDC;

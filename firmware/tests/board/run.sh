#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-board.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -Ifakes -I../wheel/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" \
    ../../main/board.c ../../main/pdm-ledc.c test-board.c -o "$bin"

# Fresh process for each boot, including failures that must latch until reset.
for case_name in fixture en_config dim_gpio timer frequency warm cool inputs duty en_high \
                 release set_duty update_duty off pullup pulldown density stalled mismatch pad_cool pad_warm \
                 task_wrap task_high task_unstable isr_wrap isr_high isr_unstable mute_restart mute_pwm
do
    "$bin" "$case_name"
    echo "PASS $case_name"
done

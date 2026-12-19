#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/hub-local.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -DHUB_SW2_SAMPLE=1 -I../board/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" ../../main/sw2_sample.c ../../main/sw2.c ../../main/light.c \
    ../../main/power_control.c ../../main/power_policy.c ../../main/pd_policy.c \
    test_sample.c -lm -o "$bin"
"$bin"
"${CC:-cc}" "$@" -Ifakes ../../main/board.c ../../main/pdm_ledc.c ../board/test_board.c -o "$bin"
for scenario in fixture pullup pulldown density stalled mismatch pad_cool pad_warm; do "$bin" "$scenario"; done
echo "PASS constant cool falling edge, gated skips, both stuck-high pads with correct duties"
echo "PASS 8192 combined ceiling, DC endpoints, EN open drain, pull and fault paths"

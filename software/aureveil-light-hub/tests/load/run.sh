#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/hub-load.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -DHUB_LOAD_BENCH=1 -I../board/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" ../../main/bench.c ../../main/pd_policy.c ../../main/power_control.c \
    ../../main/power_policy.c ../../main/light.c ../../main/sw2.c ../../main/settings_policy.c \
    test_bench.c -lm -o "$bin"
"$bin"
"${CC:-cc}" "$@" ../../main/board.c ../board/test_board.c -o "$bin"
for scenario in fixture pullup pulldown; do "$bin" "$scenario"; done
echo 'PASS board pull-up, input keys and independent PWM limits'

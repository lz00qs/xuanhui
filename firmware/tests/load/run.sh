#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-load.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -DXH_LOAD_BENCH=1 -I../board/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" ../../main/bench.c ../../main/pd-policy.c ../../main/power-control.c \
    ../../main/power-policy.c ../../main/light.c ../../main/wheel.c ../../main/settings-policy.c \
    test-bench.c -lm -o "$bin"
"$bin"
"${CC:-cc}" "$@" ../../main/board.c ../board/test-board.c -o "$bin"
for scenario in fixture pullup pulldown; do "$bin" "$scenario"; done
echo 'PASS board pull-up, input keys and independent PWM limits'

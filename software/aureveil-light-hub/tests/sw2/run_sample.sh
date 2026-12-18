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
"${CC:-cc}" "$@" ../../main/board.c ../board/test_board.c -o "$bin"
for scenario in fixture pullup pulldown; do "$bin" "$scenario"; done
echo "PASS 4096 hardware ceiling, EN open drain, pull and fault paths"

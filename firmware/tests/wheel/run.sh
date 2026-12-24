#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-wheel.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -I../board/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" ../../main/wheel.c ../../main/light.c ../../main/pd-policy.c \
    ../../main/power-policy.c test-wheel.c -lm -o "$bin"
"$bin"
"${CC:-cc}" "$@" ../../main/lamp-control.c ../../main/wheel.c ../../main/light.c \
    ../../main/power-control.c ../../main/power-policy.c ../../main/pd-policy.c \
    test-control.c -lm -o "$bin"
"$bin"

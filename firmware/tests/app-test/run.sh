#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-app-test.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -DXH_APP_TEST=1 -I../board/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" ../../main/pd-policy.c ../../main/power-policy.c ../../main/power-control.c \
    ../../main/light.c ../../main/lamp-control.c ../../main/app-test-board.c test-board.c -lm -o "$bin"
"$bin"

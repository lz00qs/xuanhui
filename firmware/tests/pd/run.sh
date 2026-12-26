#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-pd.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" -I../../main \
    ../../main/pd-policy.c test-pd.c -o "$bin"
"$bin"
"${CC:-cc}" "$@" -Ifakes -I../board/fakes -I../../main \
    ../../main/pd-policy.c ../../main/ch224q.c test-ch224q.c -o "$bin"
"$bin"
# The CH340 variant must link without any CH224Q driver or I2C functions.
"${CC:-cc}" "$@" -DXH_DEV_BOARD=1 \
    -I../api/fakes -I../board/fakes -I../wheel/fakes -I../ble/fakes -I../../main \
    ../../main/pd.c test-dev-board.c -o "$bin"
"$bin"
"${CC:-cc}" "$@" -Wno-unused-parameter \
    -I../api/fakes -I../board/fakes -I../wheel/fakes -I../ble/fakes -I../../main \
    ../../main/pd-policy.c test-recheck.c -o "$bin"
"$bin"

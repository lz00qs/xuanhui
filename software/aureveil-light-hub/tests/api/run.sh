#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/hub-api.XXXXXX")
trap 'rm -f "$bin" "$bin.o"' EXIT
json=../../managed_components/espressif__cjson/cJSON
set -- -std=c11 -Wall -Wextra -Werror -pedantic -Ifakes -I../board/fakes -I../../main -I"$json"
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
# Apple marks sprintf in the vendor source as deprecated. Keep Werror for our code.
"${CC:-cc}" "$@" -Wno-deprecated-declarations -c "$json/cJSON.c" -o "$bin.o"
set -- "$@" "$bin.o" ../../main/light_api.c ../../main/light.c \
    ../../main/pd_policy.c ../../main/power_control.c ../../main/power_policy.c \
    ../../main/sw2.c
"${CC:-cc}" "$@" test_api.c -lm -o "$bin"
"$bin"
"${CC:-cc}" "$@" -DHUB_SW2_SAMPLE=1 -I../sw2/fakes -I../settings/fakes -Wno-unused-parameter \
    ../../main/power.c ../../main/power_selftest.c ../../main/settings_policy.c \
    ../../main/sw2_sample.c ../../main/homekit_policy.c test_switch.c -lm -o "$bin"
"$bin"

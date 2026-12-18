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
"${CC:-cc}" "$@" "$bin.o" ../../main/light_api.c ../../main/light.c \
    ../../main/pd_policy.c ../../main/power_control.c ../../main/power_policy.c \
    ../../main/sw2.c test_api.c -lm -o "$bin"
"$bin"

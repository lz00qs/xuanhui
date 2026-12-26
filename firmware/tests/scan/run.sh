#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-scan.XXXXXX")
trap 'rm -f "$bin" "$bin.o"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -Ifakes -I../api/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" -Dmalloc=scan_test_alloc -Dfree=scan_test_free -c ../../main/wifi-scan.c -o "$bin.o"
"${CC:-cc}" "$@" test-scan.c "$bin.o" -o "$bin"
"$bin"

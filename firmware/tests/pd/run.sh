#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-pd.XXXXXX")
trap 'rm -f "$bin"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -pedantic -I../../main \
    ../../main/pd-policy.c test-pd.c -o "$bin"
"$bin"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -pedantic -Ifakes -I../board/fakes -I../../main \
    ../../main/pd-policy.c ../../main/ch224q.c test-ch224q.c -o "$bin"
"$bin"

#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/hub-pd.XXXXXX")
trap 'rm -f "$bin"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -pedantic -I../../main \
    ../../main/pd_policy.c test_pd.c -o "$bin"
"$bin"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -pedantic -Ifakes -I../board/fakes -I../../main \
    ../../main/pd_policy.c ../../main/ch224q.c test_ch224q.c -o "$bin"
"$bin"

#!/bin/sh
# Program-scope globals on the stock driver (no hooks). sh globals.sh [run]
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/globals.XXXXXX) || exit 1
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal "$here/globals_check.m" -o "$out/check" || exit 1
WEXRT_DISABLE=1 "$out/check" "$@"

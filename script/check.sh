#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cc -std=c11 -Wall -Wextra -Werror -O2 -I Sources/Pixels/include Sources/Pixels/Pixels.c Tests/Portable/check.c -o "$out/check"
"$out/check"

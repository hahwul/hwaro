#!/usr/bin/env bash
set -euo pipefail
base="${HWARO_BASELINE_BIN:-$(dirname "$PWD")/hwaro-baseline/bin/hwaro}"
[ -x "$base" ] || { echo "no baseline binary at $base — run: ruto baseline" >&2; exit 1; }
shards build
scripts/check_no_toplevel_effects.sh
scripts/verify_byte_identity.sh "$base" bin/hwaro "$@"

#!/usr/bin/env bash
set -euo pipefail

# One Crystal spec binary per cache. A line filter changes runtime selection
# only, so the same file can reuse the compiler cache across line numbers.
if [ "$#" -gt 0 ]; then
    key=$(printf '%s' "${1%%:*}" | tr -c 'A-Za-z0-9' '-')
    export CRYSTAL_CACHE_DIR="${CRYSTAL_CACHE_DIR:-${TMPDIR:-/tmp}/hwaro-spec-cache/$key}"
    mkdir -p "$CRYSTAL_CACHE_DIR"
fi

# On Linux, exporting every closure can overflow the linker's version table.
if [ "$(uname -s)" = Linux ]; then
    set -- --link-flags=-Wl,--no-export-dynamic "$@"
fi
exec crystal spec "$@"

# Sourced by the focused spec routes. Line filters share a file's cache.
if [ -z "${CRYSTAL_CACHE_DIR:-}" ]; then
    key=$(printf '%s' "${1%%:*}" | tr -c 'A-Za-z0-9' '-') || exit 1
    export CRYSTAL_CACHE_DIR="${TMPDIR:-/tmp}/hwaro-spec-cache/$key"
fi
mkdir -p "$CRYSTAL_CACHE_DIR"

#!/usr/bin/env bash
set -euo pipefail
dir="$(dirname "$PWD")/hwaro-baseline"
if [ -d "$dir" ]; then
    git -C "$dir" checkout --detach "${1-main}"
else
    git worktree add --detach "$dir" "${1-main}"
fi
[ -e "$dir/lib" ] || ln -s "$PWD/lib" "$dir/lib"
(cd "$dir" && shards build)
echo "baseline: $dir/bin/hwaro"

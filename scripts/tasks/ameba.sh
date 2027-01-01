#!/usr/bin/env bash
set -euo pipefail
shards check --local >/dev/null 2>&1 || shards install --frozen
version=$(shards version lib/ameba)
if [[ ! -x bin/ameba || "$(bin/ameba --version)" != "$version" ]]; then
    mkdir -p bin
    crystal build lib/ameba/src/cli.cr -o bin/ameba --release
fi

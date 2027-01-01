#!/usr/bin/env bash
if [ ! -x bin/hwaro ]; then
    echo "note: bin/hwaro is not built — functional specs that spawn it will be skipped (run: shards build)" >&2
elif [ -n "$(find src -newer bin/hwaro -name '*.cr' -print -quit)" ]; then
    echo "warning: bin/hwaro is older than src/ — functional specs will run the OLD binary (run: shards build)" >&2
fi

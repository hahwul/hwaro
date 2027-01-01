#!/usr/bin/env bash
set -euo pipefail

FRIENDS_DIR=".test_friends"

# Always clean up the friends directory when the task finishes
trap 'rm -rf "$FRIENDS_DIR"' EXIT

# List of known hwaro user repositories and their documentation directories.
# Format: "owner/repo" "doc-path"
declare -a friends=(
    "omarluq/termisu docs-web"
    "hahwul/dalfox docs"
    "owasp-noir/noir docs"
    "chei-l/chei-l.github.io ."
)

# Ensure we have a built binary
if [ ! -f "bin/hwaro" ]; then
    echo "Building hwaro binary..."
    ruto build
fi

# Absolute path to the binary, resolved once from the project root.
# Using an absolute path keeps the build step independent of how deep
# a friend's doc-path is — including "." when the repo root *is* the site.
HWARO_BIN="$PWD/bin/hwaro"

echo ""
echo "Testing hwaro friend sites"
echo "──────────────────────────────────────────────"
echo ""

total=${#friends[@]}
passed=0
failed=0
results=()

for friend in "${friends[@]}"; do
    read -r repo doc_path <<< "$friend"

    echo "▸ $repo → $doc_path"

    repo_name=$(basename "$repo")
    repo_dir="$FRIENDS_DIR/$repo_name"

    # Clone or update repository (shallow clone for speed)
    if [ -d "$repo_dir" ]; then
        git -C "$repo_dir" fetch --depth 1 origin &>/dev/null || true
        if git -C "$repo_dir" show-ref --verify --quiet refs/remotes/origin/main; then
            git -C "$repo_dir" reset --hard origin/main &>/dev/null
        else
            git -C "$repo_dir" reset --hard origin/master &>/dev/null
        fi
    else
        git clone --depth 1 "https://github.com/$repo.git" "$repo_dir" &>/dev/null
    fi

    site_path="$repo_dir/$doc_path"

    if [ ! -d "$site_path" ]; then
        echo "    ✗ Documentation directory not found: $doc_path"
        results+=("✗ $repo ($doc_path) — directory not found")
        ((++failed))
        echo ""
        continue
    fi

    echo "    ... Building..."

    if (cd "$site_path" && "$HWARO_BIN" build -q); then
        echo "    ✓ Build successful"
        results+=("✓ $repo ($doc_path)")
        ((++passed))
    else
        echo "    ✗ Build failed"
        results+=("✗ $repo ($doc_path) — build failed")
        ((++failed))
    fi

    echo ""
done

# Pretty summary
echo "──────────────────────────────────────────────"
echo "Results ($passed/$total passed)"
echo ""

for result in "${results[@]}"; do
    echo "    $result"
done

echo ""

if [ $failed -eq 0 ]; then
    echo "✓ All friend sites build successfully!"
else
    echo "! $failed friend site(s) failed to build."
    exit 1
fi

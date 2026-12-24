# Keep the generated file in sync with the full lock, but don't fetch the
# development-only linter when building the release binary.
builtins.removeAttrs (import ./shards.nix) [ "ameba" ]

# Hwaro - Agent Instructions

Hwaro is a fast, lifecycle-driven static site generator written in Crystal
(>= 1.21): a hook-based build pipeline, pluggable content processors,
multi-layer caching and fiber-parallel rendering. **`.github/ARCHITECTURE.md` is the
map** — directory layout, the build pipeline, every registry, and a
"where does X go" table. This file is the rules.

## Build, test, lint

Use Ruto 0.2.0 or newer for task argument validation and forwarding.

```bash
ruto build              # shards install && shards build → bin/hwaro
ruto test               # crystal spec — the whole suite, ONE process
ruto test-shards        # CI-sized binaries, sequentially (Python 3.9+)
ruto test-shards -- --matrix  # list current shard names and cache fingerprints
ruto test-file -- PATH     # one spec file (or file:line) in its own compiler cache
ruto test-dir -- DIR       # every spec under a directory, same isolation
ruto check              # crystal tool format --check + bin/ameba   (CI gates on both)
ruto fix                # crystal tool format + bin/ameba --fix
ruto baseline           # build main into ../hwaro-baseline/bin/hwaro
ruto verify             # byte-identity gate: baseline vs bin/hwaro (add -- --serve --deploy)
ruto dev                # serve the docs site (bin/hwaro serve -i docs)
```

- Run the suite as a **single** `crystal spec` process per compiler cache.
  `crystal spec` links every run to the same fixed path under
  `~/.cache/crystal`, so two concurrent invocations clobber each other's
  binary and produce plausible-looking nonsense. `ruto test-file` /
  `ruto test-dir` point `CRYSTAL_CACHE_DIR` at a **per-target** directory under
  `$TMPDIR/hwaro-spec-cache/`, so they are safe alongside `ruto test` and
  alongside each other, and a re-run of the same target reuses the last
  compile (~2× faster). `ruto clean` removes them; export
  `CRYSTAL_CACHE_DIR` yourself to override.
- On Linux a bare `crystal spec` dies at load ("symbol lookup error … version
  <garbage>"): pass `--link-flags=-Wl,--no-export-dynamic`, as the `ruto`
  tasks and CI do (see the Linux routes in `Rutofile`).
- Linux and Windows CI use `scripts/spec_shards.py` to discover every
  `spec/**/*_spec.cr` and build one binary per shard. Each compiler exits
  before its tests start. Use `ruto test-shards -- NAME` to reproduce one job
  or `ruto test-shards` for all of them in sequence. Keep `ruto test` for
  checking the full suite in one process.
- Functional, CLI and service specs share the CLI build. Specs that use
  `hwaro_binary` directly join that group too. Other specs run without the
  CLI in CI. Keep shared helpers under `spec/support/` and require them
  explicitly. Pure utilities can require `spec` and their subject directly.
  Use `support/unit_helper` for temp directories and log capture, and
  `support/sass_helper` for standalone Sass tests.
- Each group splits by file at 5 MiB of spec source or 240 estimated
  seconds, whichever comes first. These budgets are heuristics. Split
  oversized files by hand. `scripts/spec_timings.json` records slow files
  from a single run (currently Linux, Crystal 1.22.3). Other files use
  one second per 64 KiB. To refresh it, build the CLI and run
  `GC_MARKERS=1 crystal spec --junit_output /tmp/hwaro-spec.xml` with the
  usual platform link flags. Run
  `python3 scripts/spec_shards.py --timings /tmp/hwaro-spec.xml` and review
  the output before replacing the JSON. Reports from disjoint shards can
  be passed together. Keeping the estimates in git makes the planner and
  workers agree even on different platforms. Verify the resulting matrix
  with `ruto test-shards -- --matrix` and `python3 -B scripts/test_spec_shards.py`.
- Mark CPU scaling comparisons with `tags: "scaling"` to run them first
  in a fresh process. Linux and Windows CI set `HWARO_SPEC_JOBS=2`. After
  the scaling pass the isolated `resource` group can run alongside the
  other examples using the same binary. Keep examples that share files
  or ports out of this group. Linux CI uses two LLVM workers up to two
  thirds of the source budget. Larger builds and Windows use one. The
  runner defaults to one GC marker thread for tests and honours an explicit
  `GC_MARKERS`. Local runs are serial unless you set
  `HWARO_SPEC_JOBS=2 ruto test-shards -- library`.
- `spec/functional/**` spawns `bin/hwaro`; rebuild it (`shards build`) before
  trusting a functional run, or the specs test the old binary (the serve
  specs mark themselves pending when it is missing).
- On Windows, `github_pages_deploy_spec.cr` sets `CRYSTAL_WORKERS=1` only
  on its `hwaro deploy` children after intermittent `0xC0000409` exits.
  Keep the static CLI and native smoke builds at their normal settings.
  If this recurs, record the command status and stderr from the failing
  run and compare repeated Pages runs with the same static binary.
- `bin/ameba` is built by `ruto ameba` (ameba 1.7 ships no executable).
- Anything that changes `shard.lock` must be followed by `ruto nix-update`.
  `flake.nix` reads the version and minimum Crystal from `shard.yml`.
- Distribution recipes live under `packaging/` (`aur/`, `chocolatey/`,
  `docker/`, `nix/`). Three stay at the root because their tool only
  looks there: `flake.nix` + `flake.lock`, `snap/snapcraft.yaml`, and
  `action.yml` (a GitHub Action is resolved from the repo root).
- CI (`.github/workflows/ci.yml`) sizes its two expensive matrices in the
  `plan` job. An ordinary source PR builds one nix system and one Docker arch;
  every push to main builds both matrices in full, and so does a PR touching
  the inputs a matrix exists to protect — `flake.*`/`packaging/nix/*.nix`
  for nix, `packaging/docker/`/`action.yml` for the image, `shard.lock`/`shard.yml`/the workflow
  for both. Widen those file lists rather than the matrices when a new input
  can break packaging. PRs confined to `spec/` and the shard runner skip
  Docker, Nix and macOS packaging. Nix also skips changes confined to
  these paths and the Docker, Windows or macOS packaging files listed in
  `plan`. Only main publishes the incremental Crystal cache and `lib/`.
- `.github/actions/test-shard` reuses Linux and Windows executables only
  on exact matches. A change to a spec rebuilds its shard. A change to a
  shared helper rebuilds every spec binary. Source, toolchain, runner image
  or build flag changes invalidate the CLI and spec binaries. Keep new
  compile-time inputs in the corresponding key. CI always runs the tests.
  Local runs rebuild by default. Reserve `--prebuilt` for verified hits.
- Nix jobs key the package and its runtime dependencies by the derivation's
  output path. They still run `nix build`, smoke tests and flake checks.
  The macOS package job caches the unmodified executable by build inputs,
  runner image and Homebrew versions. It always bundles and signs the
  libraries again and tests the extracted archive. GitHub scopes executable
  and Nix caches written by a PR to that PR.
- Parallelism comes from Crystal's execution contexts: `src/main.cr` sizes the
  default `Fiber::ExecutionContext::Parallel` (honours `CRYSTAL_WORKERS`).
  **Never reintroduce `-Dpreview_mt`** — its legacy scheduler can spin forever
  at process exit. Code that mutates shared state from worker fibers guards
  it with a `Mutex`; directory creation goes through `Utils::FileSafe.mkdir_p`.

## Behaviour-preserving changes (refactors, splits, dedups)

Generated output is the contract. Before opening a structural PR:

1. `ruto baseline` once (a `main` binary in a sibling worktree), then
   `ruto verify` — it inits and builds every scaffold, builds `docs/` and a
   generated corpus (cold and warm `--cache`), runs every importer,
   convert/export, and diffs `--help`/`--json` surfaces. `--serve` and
   `--deploy` add the incremental-rebuild and deploy tiers.
2. `scripts/check_no_toplevel_effects.sh` (run by `ruto verify`) enforces the
   file-split convention; `spec/unit/registration_order_spec.cr` pins the
   hand-maintained registries (contents, and order where it matters).
3. Move-only commits first (`git diff --color-moved=dimmed-zebra` should show
   only moves), edits in separate commits. A regression spec added with a fix
   must be shown failing on the pre-fix code.

### Splitting a large file

Parts live in a directory named after the owner (`render.cr` → `render/*.cr`)
and **only reopen the same type**; the owner keeps its path, its ivars, its
load-time statements (`Registry.register`, …) and an explicit, ordered
`require "./render/x"` list. No globs, no new mixin modules, no ivar
declarations in parts. Full rules and the current list of split owners are
in `.github/ARCHITECTURE.md`.

## Coding patterns

### Security
- HTML/XML output: `Utils::TextUtils.escape_xml(value)` or `HTML.escape(value)`.
- Inline JS: escape `</` → `<\/` in JSON data to prevent `</script>` breakout.
- Front matter and config values: safe casts (`.as_s?`, `.as_bool?`, `.as_i?`,
  `.as_a?`) on `TOML::Any` / `YAML::Any` / `JSON::Any`, never unchecked `.as_s`.
- Crinja filter args: `.to_s`, not `.as_s`.
- Paths: `PathUtils.sanitize_path` for user-provided or content-derived paths;
  config.toml is a trusted boundary (do not guard config path escapes).
- Published project-local symlinks (`content/`, `static/`, Sass, asset bundles): use
  `PathUtils.publishable_project_source?` so resolved targets outside the
  project or inside `.git/`, `.hwaro/`, or dotenv files are skipped.
- If a security policy changes rendered output without a config edit, bump
  the security policy suffix in Initialize's cache checksum so `--cache`
  rebuilds existing sites once.
- Vendored shard bugs (markd, crinja, toml, tartrazine) are patched in
  `src/ext/`, not worked around at call sites.

### Performance
- Prefer `String.build` with char-by-char iteration over chained `.gsub`.
- Bounded substrings (`html[pos, n]`) instead of `html[pos..]` in loops.
- Cache `Crinja::Value` arrays per section/page; clear them at every reset
  point (see `invalidate_caches_for_pages`).
- Tartrazine is only thread-safe through `src/ext/tartrazine_mt_fix.cr`;
  highlighting goes through `ServerHighlighter`, which bounds concurrent
  tokenization (`TOKENIZE_SLOTS`) to keep the GC allocation lock calm.

### Logging
- `Logger.action(label, message, role = Role::Success)` for file operations,
  `Logger.progress(current, total)`, `Logger.outcome`, `Logger::Receipt`;
  levels `debug`/`info`/`warn`/`error`/`success`.
- Every command honours `--quiet`/`-q` (info/action/progress/success and the
  banner off; warn/error still on stderr) and `NO_COLOR`. A command that
  handles `--json` itself exits through `Runner.exit_with_error_payload`.
- Machine-readable lines (`hwaro serve: ready url=…`, `--json` envelopes) are
  contracts; keep their bytes.

### Registries
Registries are explicit lists (`Hooks.all`, `register_default_commands`,
`register_sub`, `SECTION_LOADERS`, `CHECK_GROUPS`, …) on purpose — they are
what a reader greps for. Add one line in the right position; the
registration-order spec tells you if a merge broke it.

### Tests
- `spec/unit/<mirror of src>/…_spec.cr`: the test for `src/a/b/c.cr` lives in
  `spec/unit/a/b/` (usually `c_spec.cr`; feature-named files such as
  `models/config/outputs_config_spec.cr` sit in the directory of the code they
  test); cross-cutting sweeps go in `spec/unit/regressions/`.
- `spec/support/`: shared helpers — `load_config` / `expect_config_error`
  (config_helper), `compile` / `compile_with` (sass_helper), `build_site`
  (build_helper: temp project, `Builder#run`, yields for assertions). Add a
  helper there instead of redefining it per file (a second top-level `def`
  silently wins, so duplicates are a trap).
- Specs that need a private method reopen the class in the spec file
  (`class Hwaro::Core::Build::Builder … def test_x`).
- Logger output is discarded by default in spec_helper.
  `with_captured_log { }` captures and returns it. No fixtures directory — inline data in
  `Dir.mktmpdir`.

## Changelog and docs
- Do not edit `CHANGELOG.md` in a PR; it is written at release time from the
  git history, so commit messages and PR descriptions should say what changed
  for users.
- User-facing changes update the docs site in both languages:
  `docs/content/**.md` and the matching `.ko.md`.
- PRs that resolve issues use `Closes #N` / `Fixes #N`.
- Commit messages: no AI attribution lines.

## Documentation site (`docs/`)
Build: `bin/hwaro build -i docs` → `docs/public/`; preview local edits with
`hwaro serve -i docs` (built docs use absolute production asset URLs). Never
run a production build while serving.

- `docs/content/` — Markdown pages (start, writing, templates, features, deploy), bilingual.
- `docs/data/sidebar.yml` / `sidebar_ko.yml` — navigation.
- `docs/templates/` — Jinja2 templates; the landing page uses its own template.
- `docs/static/assets/css/` — numbered by load order.
- Front matter is TOML (`+++`) by convention; `weight` orders pages, `toc = true` for long ones.

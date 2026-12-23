+++
title = "Sass/SCSS"
description = "Built-in SCSS compilation in pure Crystal, no external tools"
weight = 18
toc = true
+++

Hwaro compiles SCSS at build time with a built-in, pure-Crystal compiler. There is no dart-sass binary to install, no npm toolchain, and no C library, consistent with Hwaro's zero-external-dependency philosophy.

## Quick Start

```toml
[sass]
enabled = true
```

Put SCSS files under `static/`:

```
static/
├── css/
│   ├── _variables.scss   # partial — never published
│   ├── _mixins.scss      # partial — never published
│   └── style.scss        # entry — compiles to /css/style.css
```

```scss
// static/css/style.scss
@use "variables";
@use "mixins";

.card {
  color: variables.$primary;
  &:hover { color: variables.$accent; }

  @include mixins.respond(768px) {
    padding: 2rem;
  }
}
```

Every non-partial `*.scss` compiles to a sibling `.css` in the output (`static/css/style.scss` → `/css/style.css`), so stylesheets keep stable URLs:

```html
<link rel="stylesheet" href="{{ url_for(path="/css/style.css") }}">
```

## Rules

- **Entries** — `*.scss` files whose name does not start with `_` compile to a sibling `.css` at the same relative path in the output.
- **Generated files** — A sitemap or feed that uses the same output path as a compiled stylesheet takes precedence in full, cached, and watched builds.
- **Partials** — `_*.scss` files never compile standalone and never publish; they are only reachable via `@use`/`@import`.
- **Raw sources are not published** — while `[sass]` is enabled, `.scss` files are excluded from the verbatim static copy.
- **Bundles** — `[[assets.bundles]]` `files` entries may name `.scss` files; while `[sass]` is enabled they compile before concatenation and then flow through the normal minify → fingerprint pipeline. With `[sass]` disabled, bundle entries concatenate verbatim (the escape hatch for pre-compiled or out-of-subset sources).
- **Watch** — `hwaro serve` recompiles all Sass entries and bundles when a `.scss` file changes in a watched directory. Serve watches project-local imports, including transitive imports outside the default watch directories and imports through project-local directory symlinks. It detects when a previously missing import becomes available, and it watches partials under `content/` and `templates/`, including files skipped by `[content] ignore`. Compile errors appear in the browser error overlay.

When a Sass entry and a hand-written `.css` file share the same output path, Hwaro warns and gives the Sass entry priority. During a rebuild that keeps the output directory, a Sass compile error leaves the last compiled stylesheet in place. If you remove the Sass entry or exclude it with `[static] exclude`, the sibling `.css` file is published as a regular static asset.

In a cached or watched rebuild, a compiled stylesheet can take the place of a directory from an earlier build, or publish under a path that used to be an output file. Hwaro clears the retired paths after Sass compilation succeeds.

## Configuration

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `enabled` | bool | `false` | Enable SCSS compilation |
| `minify` | bool | `true` | Minify compiled CSS (same minifier as the asset pipeline) |

## Supported Subset

Custom property values can include a balanced brace block alongside other tokens. This works in style rules, mixins, and descriptor blocks such as `@font-face`, including when the name uses interpolation after a literal `--` prefix (`--#{$name}`). CSS minification preserves the tokens and spacing of these brace-block values.

Custom property names beginning with `--` can also contain CSS escapes, including when the name contains Sass interpolation.

CSS custom functions with a literal `--` prefix, such as `@function --accent(--color <color>) returns <color>`, pass through to the browser. Their `result` descriptors preserve CSS tokens and accept Sass interpolation (`#{...}`).

Empty CSS definitions such as `@function --accent() {}` and `@keyframes fade {}` stay in the output. Empty `@media` and `@supports` blocks are omitted.

Hwaro implements a practical SCSS subset, the features hand-written site stylesheets actually use:

| Feature | Support |
|---------|---------|
| `$variables` | ✅ with `!default` / `!global`, lexical scoping and shadowing |
| Nested rules | ✅ including selector lists (cartesian combination) |
| `&` parent selector | ✅ `&:hover`, `&.mod`, BEM `&__elem` / `&--mod`, selector lists in `:nth-child(… of &)` and `:nth-last-child(… of &)` |
| `#{...}` interpolation | ✅ selectors, property names, values, at-rule preludes, strings, `url()`. Full expressions inside; strings render unquoted at every nesting level, lists included (`#{("a", "b")}` → `a, b`) |
| Partials + `@use` | ✅ namespaces (`colors.$primary`), `as x`, `as *`, load-once, `with (...)` configuration |
| `@forward` | ✅ `show` / `hide` filters, `as prefix-*` |
| `@import` (Sass files) | ✅ classic global-merge semantics, including a partial that only `@forward`s (`@import "components"` → `components/_index.scss`); plain-CSS forms pass through |
| `@mixin` / `@include` | ✅ default values, keyword arguments, variadic `$args...` (extra keywords land in `meta.keywords()`), spreads (keywords forward through `$args...`), `@content` blocks with arguments (`@content(1px)` / `@include m using ($a)`) |
| `@function` / `@return` | ✅ user functions callable in values, defaults/keywords/variadic, recursion |
| `@extend` + `%placeholders` | ✅ simple-selector targets, compound unification, `!optional`; un-extended placeholders never emit (see deviations) |
| `&` in SassScript | ✅ `if(&, "&", "")` and friends. The parent selector as a value, `null` at the root |
| Control flow | ✅ `@if` / `@else if` / `@else`, `@each` (with destructuring), `@for` (`through`/`to`, descending), `@while` |
| SassScript expressions | ✅ arithmetic (`+ - * / %`, classic slash-division rule), comparisons, `and`/`or`/`not`, strings, lists, maps (see deviations for `/`) |
| Unit conversion | ✅ `px`/`cm`/`mm`/`q`/`in`/`pt`/`pc`, `deg`/`grad`/`rad`/`turn`, `s`/`ms`, `Hz`/`kHz`, `dpi`/`dpcm`/`dppx` convert in arithmetic, comparisons, `==`, and `math.*` |
| Nested properties | ✅ `font: 12px serif { family: sans; }` → `font`, `font-family` (recursive) |
| Built-in functions | ✅ `sass:math` (incl. `log` / `hypot` / trigonometry), `sass:string` (incl. `insert` / `split`), `sass:list` (incl. `zip` / `set-nth` / `slash` / `is-bracketed`), `sass:map` (incl. `set` / `deep-merge` / `deep-remove`), `sass:meta` (incl. `keywords` / `variable-exists` / `function-exists` / `mixin-exists` / `content-exists` / `get-function` / `call`), `sass:selector` (string-level `parse` / `nest` / `append` / `unify` / `replace` / `is-superselector` / `simple-selectors`; `replace` shares the `@extend` subset's limits: compound `$original` only, no pseudo-class recursion, first prefix order only), `sass:color` subset (incl. `channel` / `hwb` / `ie-hex-str`) + legacy global names (`map-get`, `nth`, `darken`, `if()`, …) |
| Module constants | ✅ `math.$pi`, `math.$e`, `math.$epsilon`, `math.$max-safe-integer`, `math.$min-safe-integer`, `math.$max-number`, `math.$min-number` |
| `@debug` / `@warn` / `@error` | ✅ `@error` fails the build with a located message |
| `@at-root` | ✅ selector and block forms, `#{&}` suffixing, `(with: ...)` / `(without: ...)` queries |
| `@media` / `@supports` in rules | ✅ bubbled out of nesting automatically; nested `@media` merge with `and` (comma lists cross-multiply); feature values evaluate expressions |
| `@keyframes`, `@font-face`, custom properties | ✅ pass through correctly |
| Plain CSS | ✅ any valid `.css` compiles to itself (whitespace-normalized) |

The `@for` loop variable uses the start bound's unit. Sass converts a compatible end bound to that unit before checking that the bound is an integer and deciding the iteration direction.

Explicit Sass calls inside a CSS calculation are evaluated before emission. For example, `calc(100% - math.div(6px, 2))` becomes `calc(100% - 3px)` with `sass:math` loaded. CSS feature checks keep the outer `calc()` syntax.

A compile stops with an error when it goes far past what a stylesheet needs, which usually means a loop or recursion without an end: 1,000,000 loop iterations, 500,000 mixin, function and `@content` calls, 100,000 `@import`s, 2,000 operators in a row, calls, blocks and expressions nested 2,500 deep, lists and maps nested 512 deep, 16 MB in one variable, value or selector, 8,192 selectors or media queries in one rule, 100 MB of selectors read and written by `@extend`, about 100 MB of CSS, 2 GB of memory, or 5 minutes. All stylesheets of a site together may come to 300 MB of CSS. After 1 MB of warnings and `@debug` messages, the rest are not shown.

A `!default` value is evaluated when the variable is unset or `null`. An existing value such as `false` or a value supplied by `@use ... with (...)` skips evaluation of the default.

In `@use "theme" with ($gap: 2rem)`, the receiving module declares the variable with `!default`. Forwarded member names treat underscores and hyphens as equivalent, including in prefixes and `show`/`hide` filters.

The default module namespace comes from the final URL component. For example, `@use "theme"` uses `theme`, `@use "theme/_index.scss"` uses `index`, and `@use "_theme.tokens.scss"` uses `theme`. Add an `as` clause when the derived name is invalid.

Unknown functions (`var()`, `clamp()`, `color-mix()`, …) pass through untouched. Arguments still evaluate (`translate($x * 2, -50%)` works), a static `calc()` folds to its number (see deviations), and a whole-token `url($v)` / `url(ns.$img)` substitutes the variable (`$` is not valid in a raw URL). A `$` embedded in a larger url token (`url(plain$x.png)`) is valid plain CSS and passes through byte-identical. dart-sass hard-errors there, and evaluates expression contents like `url($a + $b)` that Hwaro keeps verbatim.

```scss
@use "sass:math";
$breakpoints: (sm: 640px, md: 768px, lg: 1024px);

@function rem($px, $base: 16px) { @return math.div($px, $base) * 1rem; }

@mixin respond($name) {
  @if not map-has-key($breakpoints, $name) { @error "unknown breakpoint #{$name}"; }
  @media (min-width: map-get($breakpoints, $name)) { @content; }
}

@each $name, $bp in $breakpoints {
  .container-#{$name} { max-width: $bp - 24px; }
}
@for $i from 1 through 12 {
  .col-#{$i} { width: math.percentage(math.div($i, 12)); }
}
.hero {
  font-size: rem(28px);
  @include respond(md) { font-size: rem(40px); }
}
```

### Colors

Color functions operate on hex literals (`#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`), the CSS color keywords (`red`, `rebeccapurple`, `transparent`), and the legacy comma spellings `rgb(…)` / `rgba(…)` / `hsl(…)` / `hsla(…)`. A color built from `hsl()` remembers its declared hue/saturation, so `hue(hsl(221, 14%, 100%))` answers `221deg`:

```scss
$brand: #336699;

.button {
  background: $brand;
  border-color: darken($brand, 10%);      // #264d73
  color: scale-color($brand, $lightness: 60%);
  box-shadow: 0 1px 2px rgba($brand, 0.4); // rgba(51, 102, 153, 0.4)
}
```

| Group | Functions |
|-------|-----------|
| Lightness | `darken`, `lighten` |
| Saturation | `saturate`, `desaturate`, `grayscale` |
| Hue | `adjust-hue`, `complement` |
| Blending | `mix`, `invert` |
| Alpha | `rgba($color, $alpha)`, `opacify` / `fade-in`, `transparentize` / `fade-out` |
| Compound | `adjust-color`, `scale-color`, `change-color` |
| Components | `red`, `green`, `blue`, `hue`, `saturation`, `lightness`, `alpha` / `opacity`, `color.channel` |
| Misc | `ie-hex-str`, `color.hwb` (both `color.hwb($h $w $b)` and `color.hwb($h, $w, $b)`) |

The same functions are available under `sass:color` with the modern names: `color.adjust`, `color.scale`, `color.change`, `color.mix`, `color.complement`, `color.grayscale`, `color.invert`, and the component getters:

```scss
@use "sass:color";
.a { border-color: color.scale(#336699, $lightness: -20%); }
```

`color.adjust`, `color.scale`, and `color.change` accept `$space: rgb` or `$space: hsl`. Hue adjustments convert `deg`, `grad`, `rad`, and `turn` to degrees. `color.channel` can read fractional RGB components before the result is written to CSS.

A computed color serializes as `#rrggbb` when opaque and `rgba(r, g, b, a)` otherwise. A color you *don't* modify keeps the exact spelling you wrote, so `#FFF` stays `#FFF`.

Colors compare by channel across spellings: `#ffffff == #FFF`, `red == #f00`, and `rgb(255, 0, 0) == #ff0000` are all true (dart-sass semantics).

### @extend

`@extend` works on simple-selector targets (a class, `%placeholder`, id, element, or pseudo), which covers how real stylesheets (Bootstrap included) use it. The target's compound is unified with the extender's final compound, ancestor compounds are prepended, and un-extended `%placeholder` rules never reach the output:

```scss
%visually-hidden { position: absolute; clip: rect(0 0 0 0); }
.sr-only { @extend %visually-hidden; }
// → .sr-only { position: absolute; clip: rect(0 0 0 0); }
```

A missing target fails the build with a located error; append `!optional` to tolerate it. See the deviations list for how the subset differs from dart-sass's full extend algorithm.

Selector-list pseudos retain their matching arms when another arm contains an unextended placeholder. For example, `:is(%unused, .card)` becomes `:is(.card)`, and `.card:not(%unused)` becomes `.card`.

### Not supported (yet)

Compound units (`px*em`, `px/s`, multiplication/division that would need numerator/denominator unit lists), `@forward ... with (...)`, `math.random` / `unique-id()` (builds must stay deterministic), the indented `.sass` syntax, and source maps.

**Unsupported directives fail the build with a located error** — Hwaro never emits silently broken CSS:

```
Error [HWARO_E_CONTENT]: Sass: static/css/style.scss:14:3: @forward ... with (...) is not supported
```

### Expression semantics

Hwaro evaluates expressions differently in values and in Sass control flow
or module configuration.

- **Value contexts are lenient.** A declaration or variable value is evaluated only when it visibly computes something: an operator between numbers, or a call to a known function. Anything else, and anything that *fails* to evaluate (`$a + 2em` with incompatible units, `min(100% - 10px, 20rem)`), keeps its verbatim text exactly as before. Existing stylesheets compile byte-identically.
- **New syntax is strict.** `@if`/`@while` conditions, `@each`/`@for` headers, `@return`, and `@use ... with` report every failure as a located build error.

### Deviations from dart-sass

- `/` follows the classic Sass division rule (dart-sass 1.x): it divides when an operand is a variable, a known function call, or parenthesized, or when the slash sits in a computing context (adjacent arithmetic, a Sass function argument, a variable declaration, interpolation, control flow). Literal-only slashes (`font: 12px/1.5`, `grid-area: 1 / 2`) stay verbatim **with the author's spacing**, whereas dart-sass reprints them compacted (`1/2`).
- Values are stored as CSS text between evaluations; types are re-derived on use. An unquoted string that *looks* like a list (`"a, b"` unquoted) is treated as one.
- Empty maps retain their type when stored in variables. Lists keep their brackets and separator when empty, and a bracketed comma list keeps its separator when it has one item. `string.split()` splits decoded characters and preserves whether the input was quoted.
- Empty maps compare equal to empty lists. Calling `list.zip()` with no arguments returns an empty comma list. `list.join()` respects comma and slash separators on empty and singleton lists.
- Map keys and `list.index()` match equivalent color literals such as `white` and `#fff`. A quoted color name is a string key.
- Unit arithmetic converts within the standard groups (length, angle, time, frequency, resolution), the left operand's unit winning. Compound units (`1px * 1em`, `math.div(1px, 1s)`) are not modeled and fall back to verbatim text.
- `and`/`or` in *value* positions only operate on real booleans, so `font-family: Franklin and Marshall` stays text. Conditions have full Sass truthiness.
- Global `min()`/`max()`/`round()`/`abs()` evaluate only when all arguments are statically comparable numbers; CSS forms (`min(5vw, 100px)`, `round(up, 101px, 10px)`) pass through. `min()`/`max()`/`clamp()` whose arguments mix incompatible units (`clamp(2rem, 1rem + 3vw, 4rem)`) stay an opaque CSS calculation, so they can sit in maps and lists, be returned from a `@function` and be passed to one.
- Numbers compare and test equal within 1e-11 like dart-sass (`0.1 * 3 == 0.3` is `true`). `math.floor()`/`ceil()`/`round()` are exact.
- Unquoted `url(...)` in `@import` and `//` inside a custom property value (`--api: https://example.com`) are raw text, never comments.
- Document queries preserve unquoted `url-prefix(https://…)` values. Empty `@keyframes` definitions also survive compilation so they can replace earlier definitions of the same animation.
- `@extend` into a selector pseudo argument (`:not(.a)`, `:is(.a)`) adds one rewritten selector with every extender appended to the argument list. Hwaro keeps the original selector when it contains no placeholders. dart-sass replaces the original and may rewrite `:not()` as chained `:not()`s.
- `rgb()`/`rgba()`/`hsl()`/`hsla()` are **not** folded in their CSS forms: `rgb(0, 0, 0)` stays verbatim where dart-sass would emit `black` (a color *function* handed such a literal still reads it as a color). Only the Sass-only `rgba($color, $alpha)` spelling, which is not valid CSS, evaluates. Likewise `grayscale()`, `invert()`, `saturate()` and `opacity()` are color functions when handed a color and plain CSS filters when handed a number (`filter: grayscale(50%)` passes through).
- A computed color serializes with integer channels: by CSS keyword when the rounded channels match one exactly (`mix(red, blue)` → `purple`, aliases in dart's spelling: `aqua`, `gray`, `fuchsia`), else as hex/`rgba()`. dart-sass 1.79+ keeps fractional channels instead (`mix(red, blue)` is `rgb(50%, 0%, 50%)` there), so the keyword form matches dart only when the computation lands on exact integers; values are off by at most one per channel either way.
- Built-in functions accept their documented keyword names (`list.append($l, x, $separator: comma)`, `string.slice($string: …, $start-at: 2)`, `darken($c, $amount: 10%)`, `map.get($map: …, $key: …)`). `map.set($map: …, $key: …, $value: …)` accepts keywords for a single key. Variadic calls such as `math.min`, `list.zip`, `selector.nest`, `map.set($map, theme, spacing, 1rem)`, and `map.merge($map, theme, (spacing: 1rem))` take positional arguments. User-defined `@mixin` and `@function` calls accept keyword arguments.
- `@extend` is a practical subset of dart-sass's algorithm: targets must be simple selectors, extends apply document-wide (dart-sass scopes them per module and forbids crossing `@media` boundaries), and when both the extended selector and the extender have ancestor compounds only the first prefix order is emitted (dart-sass "weaves" both). Shared leading prefixes merge (`.nav %p` extended by `.nav > .c` → `.nav > .c`).
- A `calc()` whose contents fold to a single static number is simplified the way dart-sass does: `calc(10px + 5px * 2)` → `20px`, `calc(9 / 21 * 100%)` → `42.8571428571%`, nested `calc`/`min`/`max`/`clamp` included (`clamp` bounds win at exact boundaries, unit spelling included). Anything not fully foldable keeps its verbatim text: `calc(100% - 20px)`, `var()`, interpolated `calc(#{…})`, unitless↔united addition or clamp, `+`/`-` without surrounding whitespace (invalid CSS that dart-sass errors on), and division producing NaN. The compiler preserves CSS calculations such as `calc()`, `min()`, and `round()` in `@supports` and the `supports()` qualifier on CSS imports so browsers can test the function and its syntax. Explicit Sass function calls still evaluate. A slash after a literal `calc()` (`font: calc(16px)/1.5`) stays verbatim like every literal slash.
- Variables in at-rule preludes and values substitute directly (`@media (min-width: $bp)` works); selectors and property names require `#{...}` interpolation (same as dart-sass).
- CSS functions such as `local()`, `env()`, and `calc()` use the Sass implementation when a user-defined function of that name is in scope.
- At-rule preludes evaluate expressions inside `(feature: value)` spans. In `@media`, the bounds of range conditions also evaluate SassScript, including both bounds in a chained comparison. Comparison operators and the query structure are preserved.
- Custom property tests with a literal `--` prefix in `@supports` or a CSS import's `supports()` qualifier preserve raw value tokens such as `$name` and `1 + 2`. `#{...}` still interpolates.
- `@container style()` preserves CSS condition tokens such as `$name` and `calc(1px + 2px)`. Use `#{...}` to insert a Sass variable or expression.
- Descriptor blocks keep declarations and comments in source order around nested at-rules, such as margin rules inside `@page`.
- Nested `@media` conditions merge with `and`. Comma-separated lists combine in outer-first order, omitting incompatible media types. Type names match case-insensitively and `all` matches any type. A fully disjoint block emits no CSS. Queries with top-level `not` or `or`, and queries separated by another at-rule such as `@supports`, retain their nesting. Inner queries that can merge stay inside any enclosing condition that could not be merged.
- `&` substitution is textual, so `&__elem` concatenates without validating the compound selector.
- Selector escapes preserve literal escaped spaces and whitespace after hexadecimal escapes, including the separate space for a descendant combinator. This also applies to minified CSS.
- In a quoted attribute selector such as `[data-label="] &"]`, the ampersand is literal. A nested selector with only literal ampersands still inherits its enclosing selector.
- Custom property values keep `$var` literal and evaluate `#{...}`, including in brace-block values. Leading and trailing whitespace is trimmed.
- Leading `@layer` order statements retain their position relative to CSS `@import` statements, and empty blocks such as `@LAYER theme {}` still establish layer order. Late top-level CSS imports move before the first rule that would prevent browsers from loading them.
- Statement at-rules such as Tailwind's `@apply` stay inside their selector and any enclosing conditions. Sass passes them through for the next CSS processor.
- A single Sass `@import` may list both local partials and CSS imports. The compiler expands the partials and emits the CSS imports as separate statements, preserving any comma-separated media queries.
- Sass `@import "theme"` prefers `theme.import.scss` or `_theme.import.scss` before the regular file. `@use "theme"` and `@forward "theme"` use the regular file. File matches take precedence over directory indexes. A trailing `/` requests the directory index directly.
- Quoted Sass import and module URLs resolve CSS escapes. Local stylesheet URLs must be non-empty. Plain CSS imports keep the original URL spelling.
- `@forward` reports a name conflict when two different modules define the same exported variable, mixin, or function. The same original member can be forwarded through multiple paths. A namespaced read of a forwarded variable sees its current value in the defining module.
- `@import` of the same file re-emits its CSS each time (classic Sass behavior); `@use` loads once.
- Configuring a module that itself uses `@forward` (`@use "lib" with (...)`) is an error rather than silently ignored.
- In `@at-root (without: media)`, surrounding conditions such as `@supports` still apply. When an `@at-root` query escapes style-rule nesting, explicit `&` and `#{&}` still resolve to the original selector.
- Output with non-ASCII content gets a single leading `@charset "UTF-8";`; source `@charset` declarations are dropped (dart-sass behavior).
- Values are substituted as text: interpolating a variable whose value contains an unbalanced quote character can confuse downstream whitespace/quote handling. Keep quote characters inside quoted strings.
- Only lowercase `.scss` extensions are treated as Sass sources; other casings publish verbatim like any static file.

## Errors

Compile failures are classified content errors (exit code 5) with `path:line:column` locations:

```
Error [HWARO_E_CONTENT]: Sass: static/css/_mixins.scss:7:12: undefined variable: "$primry"
```

During `hwaro serve`, errors show in the browser overlay. Hwaro compiles all standalone SCSS entries successfully before replacing any of their CSS files.

## Interplay with Other Features

- **Asset pipeline** — compiled standalone entries keep stable (non-fingerprinted) URLs and resolve through `asset()`'s passthrough. For fingerprinting, reference the `.scss` file from a bundle instead.
- **Auto-includes** — `[auto_includes]` links compiled `.css` for publishable SCSS entries in its configured directories, including entries in hidden paths.
- **Build hooks** — Tailwind/PostCSS and full dart-sass projects can still run through `[build] hooks.pre` and point Hwaro at the compiled output.
- **Cache** — Sass recompiles on every full build (it does not participate in the incremental page cache). Deleting or renaming an entry `.scss` removes its previously compiled `.css` on the next `--cache` build, like any other output.

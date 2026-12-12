# Single source of truth for the "Hwaro Ember" design-token system shared by
# every init scaffold.
#
# One warm identity, both schemes: every color token is a `light-dark()` pair
# resolved by the page's `color-scheme`, so all scaffolds (including the
# default `simple`) adapt to the OS scheme automatically. A visitor can pin
# one side via the theme switcher: it sets `data-theme` on `<html>` and the
# `:root[data-theme=…]` rules below re-resolve every token — no second
# stylesheet, no dark scaffold variants.
#
# Rules of the system:
#   * Scaffold component CSS never hardcodes a color — everything goes
#     through these tokens (a hygiene spec enforces this).
#   * Layout tokens (--header-h, --sidebar-w, --content-max-w, --bg-sidebar,
#     radius overrides) are per-scaffold and injected through `root_block`'s
#     `layout` hook.
#   * Emission is deterministic: pure string builders, no state.
module Hwaro
  module Services
    module Scaffolds
      module DesignTokens
        # The full shared `:root` prelude: color tokens (light-dark pairs),
        # the fluid type scale, the 8px spacing scale, shape/depth/motion
        # tokens, and the font stacks — plus a static-light fallback for
        # browsers that predate `light-dark()` (Baseline 2024). `layout`
        # lines are appended inside `:root` so scaffolds add their own
        # geometry without re-declaring the vocabulary.
        def self.root_block(layout : String = "") : String
          layout_lines = layout.strip.empty? ? "" : "\n  /* Layout (scaffold-specific) */\n#{layout.strip.lines.join("\n") { |l| "  #{l.strip}" }}\n"
          <<-CSS
            :root {
              /* ── Hwaro Ember tokens ─────────────────────────────────────
                 One warm identity, both schemes. Colors are light-dark()
                 pairs resolved by color-scheme; the theme switcher pins
                 one side via [data-theme] at the end of the sheet. Browsers
                 without light-dark() (pre-2024) get the static light
                 palette from the fallback block below. */
              color-scheme: light dark;

              /* Accent — the single ember. */
              --primary:        light-dark(#ad4124, #f68860);
              --primary-strong: light-dark(#89331d, #ffa783);
              --primary-tint:   color-mix(in srgb, var(--primary) 8%, transparent);
              --selection:      color-mix(in srgb, var(--primary) 22%, transparent);

              /* Reading progress on posts and chapters. */
              --rule-from: light-dark(#c55933, #ffa783);
              --rule-to:   light-dark(#89331d, #e77950);

              /* Ink — a three-step ramp. */
              --heading:        light-dark(#24221f, #f6f1e9);
              --text:           light-dark(#302e2a, #e5e0d9);
              --text-secondary: light-dark(#58554e, #c4bfb6);
              --text-muted:     light-dark(#6b655d, #aca69c);

              /* Surfaces & edges. */
              --bg:            light-dark(#faf9f6, #191816);
              --bg-subtle:     light-dark(#f3f1eb, #211f1c);
              --bg-raised:     light-dark(#fffefb, #252421);
              --bg-code:       light-dark(#efede7, #2a2825);
              --border:        light-dark(#dedbd2, #3b3834);
              --border-subtle: light-dark(#e6e3dc, #32302d);
              --edge:  color-mix(in srgb, var(--text) 8%, transparent);
              --glass: color-mix(in srgb, var(--bg) 85%, transparent);
              --scrim: light-dark(rgba(0, 0, 0, 0.4), rgba(0, 0, 0, 0.6));

              /* Support hues (info boxes only — the accent stays singular). */
              --warn: light-dark(#b07d2e, #d9a45a);
              --ok:   light-dark(#5e8c61, #8fb491);

              /* Syntax (hljs classes; client and server highlighting). */
              --code-comment:  light-dark(#a1907c, #8a8073);
              --code-keyword:  light-dark(#b03a2e, #f0846f);
              --code-string:   light-dark(#5f7032, #b7c06a);
              --code-number:   light-dark(#9a6a14, #e8a83f);
              --code-func:     light-dark(#2f6a5a, #8ec5a3);
              --code-type:     light-dark(#b0641c, #e6914f);
              --code-variable: light-dark(#8a4a3a, #e8b0a0);
              --code-attr:     light-dark(#45617a, #93b5c8);
              --code-symbol:   light-dark(#8a4368, #d79bb8);

              /* Type scale — minor third (1.2), fluid. */
              --step--1: clamp(0.83rem, 0.81rem + 0.11vw, 0.89rem);
              --step-0:  clamp(1rem, 0.96rem + 0.22vw, 1.125rem);
              --step-1:  clamp(1.2rem, 1.13rem + 0.35vw, 1.4rem);
              --step-2:  clamp(1.44rem, 1.32rem + 0.61vw, 1.78rem);
              --step-3:  clamp(1.73rem, 1.53rem + 0.98vw, 2.28rem);
              --step-4:  clamp(1.85rem, 1.4rem + 2.5vw, 3rem);
              --step-5:  clamp(2.49rem, 2.12rem + 1.84vw, 3.5rem);

              /* Space — 8px rhythm. */
              --space-1: 0.25rem;
              --space-2: 0.5rem;
              --space-3: 0.75rem;
              --space-4: 1rem;
              --space-5: 1.5rem;
              --space-6: 2.5rem;
              --space-7: 4rem;
              --space-8: 6rem;

              /* Shape, depth, motion, measure. */
              --measure: 68ch;
              --radius: 6px;
              --radius-sm: 4px;
              --shadow-sm: 0 1px 2px light-dark(rgba(48, 46, 42, 0.05), rgba(0, 0, 0, 0.3));
              --shadow:    0 2px 8px light-dark(rgba(48, 46, 42, 0.08), rgba(0, 0, 0, 0.4));
              --shadow-lg: 0 16px 70px light-dark(rgba(48, 46, 42, 0.18), rgba(0, 0, 0, 0.5));
              --ease-out: cubic-bezier(0.16, 1, 0.3, 1);
              --transition: 0.15s var(--ease-out);
              --transition-slow: 0.45s var(--ease-out);
              --glass-filter: saturate(150%) blur(16px);

              /* Faces. */
              --font-serif: "Charter", "Bitstream Charter", "Iowan Old Style", "Palatino Linotype", Georgia, "Noto Serif KR", serif;
              --font-sans: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
              --font-mono: ui-monospace, "SF Mono", "Cascadia Code", Menlo, Consolas, monospace;#{layout_lines}
            }

            /* Pre-light-dark() browsers: pin the static light palette so the
               site stays fully styled (they would otherwise collapse to UA
               defaults — var() with an invalid value is not a cascade
               fallback). A *-dark site renders light there: readable and
               on-brand. */
            @supports not (color: light-dark(#000, #fff)) {
              :root {
                --primary: #ad4124;
                --primary-strong: #89331d;
                --primary-tint: rgba(173, 65, 36, 0.08);
                --selection: rgba(173, 65, 36, 0.22);
                --rule-from: #c55933;
                --rule-to: #89331d;
                --heading: #24221f;
                --text: #302e2a;
                --text-secondary: #58554e;
                --text-muted: #6b655d;
                --bg: #faf9f6;
                --bg-subtle: #f3f1eb;
                --bg-raised: #fffefb;
                --bg-code: #efede7;
                --border: #dedbd2;
                --border-subtle: #e6e3dc;
                --edge: rgba(48, 46, 42, 0.08);
                --glass: rgba(250, 249, 246, 0.85);
                --scrim: rgba(0, 0, 0, 0.4);
                --warn: #b07d2e;
                --ok: #5e8c61;
                --code-comment: #a1907c;
                --code-keyword: #b03a2e;
                --code-string: #5f7032;
                --code-number: #9a6a14;
                --code-func: #2f6a5a;
                --code-type: #b0641c;
                --code-variable: #8a4a3a;
                --code-attr: #45617a;
                --code-symbol: #8a4368;
                --shadow-sm: 0 1px 2px rgba(48, 46, 42, 0.05);
                --shadow: 0 2px 8px rgba(48, 46, 42, 0.08);
                --shadow-lg: 0 16px 70px rgba(48, 46, 42, 0.18);
              }
            }

            /* Manual scheme override — the theme switcher sets `data-theme`
               on <html> to pin one side of every light-dark() token above;
               no attribute (auto) follows the OS scheme. */
            :root[data-theme="light"] { color-scheme: light; }
            :root[data-theme="dark"] { color-scheme: dark; }
            CSS
        end

        # The ember-warm syntax-highlight theme, colored entirely through the
        # `--code-*` tokens so it follows the resolved scheme in every
        # highlight mode (client CDN, client self-hosted, and server-side
        # Tartrazine output — all emit the same hljs classes). `.hljs` itself
        # stays transparent so code sits on the `--bg-code` well set by `pre`.
        def self.highlight_css : String
          <<-CSS
            /* Syntax highlighting — ember-warm, token-driven (recolor via --code-*). */
            .hljs-comment, .hljs-quote { color: var(--code-comment); font-style: italic; }
            .hljs-keyword, .hljs-selector-tag, .hljs-literal, .hljs-section, .hljs-doctag { color: var(--code-keyword); }
            .hljs-string, .hljs-regexp, .hljs-addition, .hljs-meta .hljs-string { color: var(--code-string); }
            .hljs-number, .hljs-built_in, .hljs-builtin-name, .hljs-bullet { color: var(--code-number); }
            .hljs-title, .hljs-title.function_, .hljs-section .hljs-title { color: var(--code-func); }
            .hljs-type, .hljs-class .hljs-title, .hljs-title.class_, .hljs-tag { color: var(--code-type); }
            .hljs-attr, .hljs-attribute, .hljs-variable, .hljs-template-variable, .hljs-name { color: var(--code-variable); }
            .hljs-selector-id, .hljs-selector-class, .hljs-selector-attr { color: var(--code-attr); }
            .hljs-symbol, .hljs-link, .hljs-meta, .hljs-params { color: var(--code-symbol); }
            .hljs-deletion { color: var(--code-keyword); }
            .hljs-emphasis { font-style: italic; }
            .hljs-strong { font-weight: 700; }

            /* Fence options: {linenos=true, hl_lines="..."} (server highlighting) */
            pre code .line.hl { display: inline-block; width: 100%; background: color-mix(in srgb, var(--code-keyword) 12%, transparent); }
            pre code .ln { user-select: none; -webkit-user-select: none; opacity: .45; }

            /* Fence filename label: {name="main.cr"} / {title="..."} */
            .code-block { position: relative; margin: var(--space-md, 1rem) 0; }
            .code-block > pre { margin: 0; border-top-left-radius: 0; border-top-right-radius: 0; }
            .code-filename { padding: 0.35rem 0.85rem; font-family: var(--font-mono, monospace); font-size: 0.78rem; color: var(--text-muted); background: color-mix(in srgb, var(--code-bg, var(--surface)) 88%, var(--text-muted)); border: 1px solid var(--border); border-bottom: 0; border-radius: var(--radius-sm) var(--radius-sm) 0 0; }

            /* Copy button: [highlight] copy / {copy=true}. The theme-neutral inline
               styles from the highlight_js tag ship in-body AFTER this stylesheet, so
               at equal specificity they would win — the doubled .code-copy-btn class
               keeps every token-based rule here strictly more specific. Named blocks
               anchor the button on .code-block itself (no extra wrapper).
               (No Jinja braces in this comment: the simple scaffold inlines this
               CSS into a template, so a literal expression here would be rendered
               — and the expanded tag's own closing style tag would cut this
               stylesheet short, spilling the rest as page text.) */
            .code-wrapper { position: relative; }
            .code-copy-btn.code-copy-btn { position: absolute; top: 0.45rem; right: 0.45rem; padding: 0.25rem 0.6rem; font-family: var(--font-mono, monospace); font-size: 0.72rem; color: var(--text-muted); background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius-sm); opacity: 0; cursor: pointer; transition: opacity 0.15s ease; }
            .code-wrapper:hover .code-copy-btn.code-copy-btn, .code-block:hover .code-copy-btn.code-copy-btn, .code-copy-btn.code-copy-btn:focus-visible { opacity: 1; }
            .code-copy-btn.code-copy-btn.copied { opacity: 1; color: var(--code-string); border-color: var(--code-string); }
            CSS
        end

        # The theme-switcher button, colored entirely through tokens so it
        # follows the resolved scheme like everything else. The three icons
        # live in the markup (see `Base#theme_toggle_html`); `data-mode`
        # picks the visible one.
        def self.theme_toggle_css : String
          <<-CSS
            /* Theme switcher — cycles auto → light → dark (script inlined in footer). */
            .theme-toggle { display: inline-flex; align-items: center; justify-content: center; width: 44px; height: 44px; padding: 0; border: none; background: transparent; color: var(--text-muted); cursor: pointer; transition: color var(--transition), transform 0.1s var(--ease-out); }
            .theme-toggle:hover { color: var(--primary); }
            .theme-toggle:active { transform: scale(0.94); }
            .theme-toggle svg { display: none; }
            .theme-toggle[data-mode="auto"] .tt-auto,
            .theme-toggle[data-mode="light"] .tt-light,
            .theme-toggle[data-mode="dark"] .tt-dark { display: block; }
            CSS
        end
      end
    end
  end
end

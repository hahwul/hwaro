# Built-in shortcode templates that ship with Hwaro.
#
# These are used as fallbacks when the user has not provided a custom
# template in templates/shortcodes/.  Users can override any built-in
# shortcode by creating a file with the same name in their project.

module Hwaro
  module Core
    module Build
      module BuiltinShortcodes
        # Direct initializer (not `||=` memoization): Crystal wraps class-var
        # initializers in a thread-safe once guard, so the first touch can't
        # race under -Dpreview_mt no matter which fiber gets there first.
        # The old lazy `@@templates ||= build_templates` was an unsynchronized
        # check-then-write that render.cr had to pre-warm defensively.
        @@templates : Hash(String, String) = build_templates

        # Per-shortcode positional argument names — `_N` maps to `POSITIONAL_PARAMS[N]`
        # at dispatch time so the documented `{{ youtube("ID") }}` form (and the
        # multi-arg `{{ gist("user", "id") }}` form) actually reach the named
        # slots that the built-in templates read.
        #
        # Order matches the templates' "Usage:" comments below. Named arguments
        # always win — aliases only fill slots the caller did not provide.
        POSITIONAL_PARAMS = {
          "shortcodes/youtube"  => ["id"],
          "shortcodes/vimeo"    => ["id"],
          "shortcodes/gist"     => ["user", "id", "file"],
          "shortcodes/tweet"    => ["user", "id"],
          "shortcodes/codepen"  => ["user", "id"],
          "shortcodes/figure"   => ["src", "alt", "caption"],
          "shortcodes/alert"    => ["type", "title"],
          "shortcodes/callout"  => ["type", "title"],
          "shortcodes/glossary" => ["key", "label"],
        }

        # Parameters a built-in template interpolates straight into a URL or
        # an `src`, with no `default(...)` behind them. Leaving one out is
        # never intentional: `{{ codepen(id="abc") }}` (no `user`) rendered a
        # perfectly well-formed iframe pointing at `https://codepen.io//embed/abc`,
        # `{{ gist(id="abc") }}` at `https://gist.github.com//abc.js`, and
        # `{{ youtube() }}` at the bare embed root — a broken embed on the
        # page, exit code 0, and nothing in the log. `alert`/`callout` are
        # absent on purpose: every one of their slots has a default.
        REQUIRED_PARAMS = {
          "shortcodes/youtube" => ["id"],
          "shortcodes/vimeo"   => ["id"],
          "shortcodes/gist"    => ["user", "id"],
          "shortcodes/tweet"   => ["user", "id"],
          "shortcodes/codepen" => ["user", "id"],
          "shortcodes/figure"  => ["src"],
        }

        # The required parameters for a built-in shortcode, or nil when the
        # template has none (or is not a built-in).
        def self.required_params(template_key : String) : Array(String)?
          REQUIRED_PARAMS[template_key]?
        end

        # Returns the full set of built-in shortcode templates keyed by
        # their template path (e.g. "shortcodes/youtube").
        def self.templates : Hash(String, String)
          @@templates
        end

        # Returns the positional parameter list for a built-in shortcode,
        # or nil if the template has no documented positional form.
        def self.positional_params(template_key : String) : Array(String)?
          POSITIONAL_PARAMS[template_key]?
        end

        private def self.build_templates : Hash(String, String)
          t = {} of String => String

          # Filled from site.data.glossary by the shortcode processor. The
          # visible definition is also the fallback in browsers without popovers.
          t["shortcodes/glossary"] = <<-HTML
            {%- if glossary_id -%}<button type="button" class="sc-glossary-term" popovertarget="{{ glossary_id | e }}">{{ glossary_label | e }}</button><span class="sc-glossary-definition" id="{{ glossary_id | e }}" popover="auto" tabindex="-1" autofocus>{{ glossary_term | e }}: {{ glossary_definition | e }}</span>{%- else -%}<span class="sc-glossary-label">{{ glossary_label | e }}</span>{%- endif -%}
            HTML

          # ── YouTube ──────────────────────────────────────────────
          # Usage: {{ youtube(id="dQw4w9WgXcQ") }}
          #        {{ youtube(id="dQw4w9WgXcQ", width="560", height="315") }}
          #        {{ youtube(id="dQw4w9WgXcQ", start="30") }}
          t["shortcodes/youtube"] = <<-HTML
            <div class="sc-video sc-video--youtube">
              <iframe
                src="https://www.youtube.com/embed/{{ id | e }}{% if start %}?start={{ start | e }}{% endif %}"
                width="{{ width | default(value='560') | e }}"
                height="{{ height | default(value='315') | e }}"
                frameborder="0"
                allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture"
                allowfullscreen
                title="{{ title | default(value='YouTube Video') | e }}"
                loading="lazy"
              ></iframe>
            </div>
            HTML

          # ── Vimeo ────────────────────────────────────────────────
          # Usage: {{ vimeo(id="123456789") }}
          t["shortcodes/vimeo"] = <<-HTML
            <div class="sc-video sc-video--vimeo">
              <iframe
                src="https://player.vimeo.com/video/{{ id | e }}"
                width="{{ width | default(value='560') | e }}"
                height="{{ height | default(value='315') | e }}"
                frameborder="0"
                allow="autoplay; fullscreen; picture-in-picture"
                allowfullscreen
                title="{{ title | default(value='Vimeo Video') | e }}"
                loading="lazy"
              ></iframe>
            </div>
            HTML

          # ── GitHub Gist ──────────────────────────────────────────
          # Usage: {{ gist(user="username", id="gist_id") }}
          #        {{ gist(user="username", id="gist_id", file="file.rb") }}
          t["shortcodes/gist"] = <<-HTML
            <div class="sc-gist">
              <script src="https://gist.github.com/{{ user | e }}/{{ id | e }}.js{% if file %}?file={{ file | e }}{% endif %}"></script>
            </div>
            HTML

          # ── Alert / Callout ──────────────────────────────────────
          # Usage: {% alert(type="warning") %}Watch out!{% end %}
          #        {% alert(type="info", title="Note") %}Some info{% end %}
          #        {% alert(type="tip") %}Named closer recommended{% endalert %}
          # Types: info, warning, danger, tip, success
          # The body is markdownified so **bold**/`code`/[links](…) render as
          # HTML — parity with the scaffold override (scaffolds/base.cr),
          # which has always piped `body | markdownify`.
          t["shortcodes/alert"] = <<-HTML
            {% set tone = type | default(value="info") | lower %}
            <div class="sc-alert sc-alert--{{ tone | e }}" role="alert">
              {% if title %}<div class="sc-alert__title">{{ title | e }}</div>{% endif %}
              <div class="sc-alert__body">{{ body | markdownify }}</div>
            </div>
            HTML

          # ── Callout (alias for alert) ────────────────────────────
          t["shortcodes/callout"] = t["shortcodes/alert"]

          # ── Figure ───────────────────────────────────────────────
          # Usage: {{ figure(src="/img/photo.jpg", alt="A photo", caption="My photo") }}
          t["shortcodes/figure"] = <<-HTML
            <figure class="sc-figure">
              <img src="{{ src | e }}" alt="{{ alt | default(value='') | e }}"{% if width %} width="{{ width | e }}"{% endif %}{% if height %} height="{{ height | e }}"{% endif %} loading="lazy">
              {% if caption %}<figcaption>{{ caption | e }}</figcaption>{% endif %}
            </figure>
            HTML

          # ── Tweet ────────────────────────────────────────────────
          # Usage: {{ tweet(user="username", id="1234567890") }}
          t["shortcodes/tweet"] = <<-HTML
            <div class="sc-tweet">
              <blockquote class="twitter-tweet">
                <a href="https://twitter.com/{{ user | e }}/status/{{ id | e }}">Tweet by @{{ user | e }}</a>
              </blockquote>
              <script async src="https://platform.twitter.com/widgets.js" charset="utf-8"></script>
            </div>
            HTML

          # ── CodePen ──────────────────────────────────────────────
          # Usage: {{ codepen(user="username", id="pen_id") }}
          #        {{ codepen(user="username", id="pen_id", tab="css,result", height="400") }}
          t["shortcodes/codepen"] = <<-HTML
            <div class="sc-codepen">
              <iframe
                height="{{ height | default(value='300') | e }}"
                style="width: 100%;"
                scrolling="no"
                src="https://codepen.io/{{ user | e }}/embed/{{ id | e }}?default-tab={{ tab | default(value='result') | e }}&amp;editable=true"
                frameborder="no"
                loading="lazy"
                allowtransparency="true"
                allowfullscreen="true"
                title="{{ title | default(value='CodePen Embed') | e }}"
              ></iframe>
            </div>
            HTML

          t
        end
      end
    end
  end
end

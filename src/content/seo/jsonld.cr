require "json"
require "../../models/config"
require "../../models/page"
require "../processors/internal_link_resolver"

module Hwaro
  module Content
    module Seo
      module JsonLd
        extend self

        # Join `path` onto `base` as a root-relative absolute URL.
        private def abs_path(base : String, path : String) : String
          "#{base}#{Utils::PathUtils.root_relative(path)}"
        end

        # A page's own URL, percent-encoded like its canonical/og:url (a raw
        # space or non-ASCII slug is not a valid schema.org URL).
        private def page_url(base : String, page : Models::Page, url_override : String? = nil) : String
          raw = if u = url_override
                  abs_path(base, u)
                else
                  page.permalink || abs_path(base, page.url)
                end
          Utils::TextUtils.encode_url_path(raw)
        end

        # ISO 8601 for datePublished/dateModified. A bare `date = 2026-03-05`
        # parses as LOCAL midnight, so the full timestamp carried the build
        # machine's offset: the same post claimed `T00:00:00+09:00` on one
        # laptop and `+00:00` in CI — a different instant each time, and not
        # the UTC midnight the feeds publish for it. A date-only value is
        # written as the date it was authored (schema.org accepts a Date). A
        # midnight written with `Z` is the same: on a UTC machine it is
        # indistinguishable from a date-only value, so it prints as a date
        # everywhere and the bytes do not depend on the build zone.
        private def iso_date(time : Time) : String
          if (time.location == Time::Location.local || time.utc?) &&
             time.hour == 0 && time.minute == 0 && time.second == 0 && time.nanosecond == 0
            time.to_s("%Y-%m-%d")
          else
            time.to_s("%Y-%m-%dT%H:%M:%S%:z")
          end
        end

        # Like abs_path, but leaves a value that already carries its own origin
        # (any `scheme:` URL, or a protocol-relative `//host/…`) untouched. A
        # site path is percent-encoded like og:image (the Organization logo is
        # the same `og.default_image`): `my logo.png` is not a valid URL raw.
        private def abs_or_external(base : String, value : String) : String
          return value if Processors::InternalLinkResolver.has_own_origin?(value)
          abs_path(base, Utils::TextUtils.encode_url_path_keep_query(value))
        end

        # Generate Article JSON-LD for a page
        def article(page : Models::Page, config : Models::Config, site : Models::Site? = nil) : String
          base = config.base_url
          url = page_url(base, page)

          date_published = page.date.try { |t| iso_date(t) }
          updated_str = page.updated.try { |t| iso_date(t) }
          desc = page.description
          image_url = if image = page.social_image
                        # Resolved like og:image (OpenGraph#resolve_image_url):
                        # an external URL as written, a site path with its
                        # path component percent-encoded.
                        if Processors::InternalLinkResolver.has_own_origin?(image)
                          image
                        else
                          abs_path(base, Utils::TextUtils.encode_url_path_keep_query(image))
                        end
                      end
          # Prefer the resolved display name from site.authors (data/authors
          # enrichment) so the schema.org author matches the visible author name
          # used on /authors/ pages, not the raw frontmatter id. Falls back to the
          # raw value when no data entry (or no site) is available.
          author_name = page.authors.first?
          if (raw_id = author_name) && (s = site)
            if author = s.authors[raw_id.strip.downcase]?
              author_raw = author.raw
              if author_raw.is_a?(Hash) && (name_val = author_raw["name"]?)
                author_name = name_val.to_s
              end
            end
          end

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "Article"
              j.field "headline", page.title
              j.field "url", url
              if dp = date_published
                j.field "datePublished", dp
              end
              if us = updated_str
                j.field "dateModified", us
              end
              if d = desc
                j.field "description", d
              end
              if img = image_url
                j.field "image", img
              end
              if name = author_name
                j.field "author" do
                  j.object do
                    j.field "@type", "Person"
                    j.field "name", name
                  end
                end
              end
            end
          end

          wrap_script(json)
        end

        # Generate CollectionPage JSON-LD for listing pages (section indexes,
        # taxonomy index/term pages, author term pages). These are collections,
        # not articles, so they use schema.org CollectionPage with a `name`
        # instead of Article/`headline`, keeping JSON-LD consistent with the
        # og:type="website" emitted on the same page (gh#522 follow-up).
        def collection_page(page : Models::Page, config : Models::Config, url_override : String? = nil) : String
          base = config.base_url
          url = page_url(base, page, url_override)

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "CollectionPage"
              j.field "name", page.title
              j.field "url", url
              if (d = page.description) && !d.empty?
                j.field "description", d
              end
            end
          end

          wrap_script(json)
        end

        # Generate BreadcrumbList JSON-LD from page ancestors
        def breadcrumb(page : Models::Page, config : Models::Config, site : Models::Site? = nil) : String
          base = config.base_url

          items = [] of Hash(String, String | Int32)

          # Home — language-prefixed so a non-default-language page's Home crumb
          # points at the localized homepage (/ko/, /ja/) rather than the
          # default-language root, matching the localized ancestor crumbs below.
          # A partial translation with no homepage of its own falls back to the
          # site root, as its ancestors fall back to the default language's.
          l = page.language
          localized = l && l != config.default_language && config.multilingual? &&
                      (site.nil? || site.home_language?(l))
          lang_prefix = localized ? "/#{l}" : ""
          items << {
            "@type"    => "ListItem",
            "position" => 1,
            "name"     => config.title,
            "item"     => Utils::TextUtils.encode_url_path("#{base}#{lang_prefix}/"),
          }

          # Ancestors. A headless (`render = false`) section publishes no page,
          # so its crumb would point `item` at a 404; it is left out.
          page.ancestors.each do |ancestor|
            next unless ancestor.render
            ancestor_url = Utils::TextUtils.encode_url_path(abs_path(base, ancestor.url))
            items << {
              "@type"    => "ListItem",
              "position" => items.size + 1,
              "name"     => ancestor.breadcrumb_title,
              "item"     => ancestor_url,
            }
          end

          # Current page (last item, no "item" URL per spec recommendation)
          items << {
            "@type"    => "ListItem",
            "position" => items.size + 1,
            "name"     => page.breadcrumb_title,
          }

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "BreadcrumbList"
              j.field "itemListElement" do
                j.array do
                  items.each do |item|
                    j.object do
                      item.each do |k, v|
                        j.field k, v
                      end
                    end
                  end
                end
              end
            end
          end

          wrap_script(json)
        end

        # Generate FAQPage JSON-LD from page extra field "faq"
        # Front matter format:
        #   schema_type = "FAQ"
        #   [[extra.faq]]
        #   question = "What is Hwaro?"
        #   answer = "A static site generator."
        def faq_page(page : Models::Page, config : Models::Config) : String
          faq_items = extract_faq_items(page)
          return "" if faq_items.empty?

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "FAQPage"
              j.field "mainEntity" do
                j.array do
                  faq_items.each do |item|
                    j.object do
                      j.field "@type", "Question"
                      j.field "name", item[:question]
                      j.field "acceptedAnswer" do
                        j.object do
                          j.field "@type", "Answer"
                          j.field "text", item[:answer]
                        end
                      end
                    end
                  end
                end
              end
            end
          end

          wrap_script(json)
        end

        # Generate HowTo JSON-LD from page extra field "howto_steps"
        # Front matter format:
        #   schema_type = "HowTo"
        #   [[extra.howto_steps]]
        #   name = "Step 1"
        #   text = "Do this first."
        def how_to(page : Models::Page, config : Models::Config) : String
          steps = extract_howto_steps(page)
          return "" if steps.empty?

          base = config.base_url
          url = page_url(base, page)

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "HowTo"
              j.field "name", page.title
              j.field "url", url
              if desc = page.description
                j.field "description", desc
              end
              j.field "step" do
                j.array do
                  steps.each_with_index do |step, idx|
                    j.object do
                      j.field "@type", "HowToStep"
                      j.field "position", idx + 1
                      j.field "name", step[:name]
                      j.field "text", step[:text]
                      if step_url = step[:url]?
                        j.field "url", step_url
                      end
                    end
                  end
                end
              end
            end
          end

          wrap_script(json)
        end

        # Generate WebSite JSON-LD with optional SearchAction (sitelinks search box)
        def website(config : Models::Config) : String
          base = config.base_url
          return "" if base.empty?

          has_search = config.search.enabled

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "WebSite"
              j.field "name", config.title
              j.field "url", "#{base}/"
              unless config.description.empty?
                j.field "description", config.description
              end
              if has_search
                j.field "potentialAction" do
                  j.object do
                    j.field "@type", "SearchAction"
                    j.field "target" do
                      j.object do
                        j.field "@type", "EntryPoint"
                        j.field "urlTemplate", "#{base}/?q={search_term_string}"
                      end
                    end
                    j.field "query-input", "required name=search_term_string"
                  end
                end
              end
            end
          end

          wrap_script(json)
        end

        # Generate Person JSON-LD from author info
        def person(name : String, config : Models::Config, url : String? = nil, image : String? = nil) : String
          base = config.base_url

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "Person"
              j.field "name", name
              if u = url
                j.field "url", abs_or_external(base, u)
              end
              if img = image
                j.field "image", abs_or_external(base, img)
              end
            end
          end

          wrap_script(json)
        end

        # Generate Organization JSON-LD from site config
        def organization(config : Models::Config, logo : String? = nil) : String
          base = config.base_url
          return "" if base.empty?

          json = JSON.build do |j|
            j.object do
              j.field "@context", "https://schema.org"
              j.field "@type", "Organization"
              j.field "name", config.title
              j.field "url", "#{base}/"
              unless config.description.empty?
                j.field "description", config.description
              end
              if logo_url = logo
                j.field "logo", abs_or_external(base, logo_url)
              end
            end
          end

          wrap_script(json)
        end

        # Auto-detect and generate schema based on page.extra["schema_type"]
        def for_page(page : Models::Page, config : Models::Config) : String
          faq, howto = extended_schemas(page, config)
          faq.empty? ? howto : faq
        end

        # The individual template variables and the combined JSON-LD block
        # use the same markup. A page can declare only one schema type.
        def extended_schemas(page : Models::Page, config : Models::Config) : {String, String}
          case page.extra["schema_type"]?.try(&.as?(String)).try(&.downcase)
          when "faq", "faqpage"
            {faq_page(page, config), ""}
          when "howto", "how-to"
            {"", how_to(page, config)}
          else
            {"", ""}
          end
        end

        # Generate both Article + BreadcrumbList + extended type JSON-LD
        def all_tags(page : Models::Page, config : Models::Config) : String
          parts = [] of String
          parts << article(page, config)
          parts << breadcrumb(page, config) unless page.home?

          extra_schema = for_page(page, config)
          parts << extra_schema unless extra_schema.empty?

          parts.join("\n")
        end

        private def wrap_script(json : String) : String
          %(<script type="application/ld+json">#{escape_for_script(json)}</script>)
        end

        # Escape HTML-significant characters as `\uXXXX` so JSON can never
        # break out of the surrounding `<script>` element. `<` etc. are
        # valid JSON escapes that decode back to the original characters in
        # any JSON parser, so the structured data stays intact. This mirrors
        # Go's `encoding/json` HTML escaping and defends against both
        # `</script>` injection and the "script data double escape" trap a
        # bare `<!--<script` would otherwise spring (gh: dogfooding find).
        private def escape_for_script(json : String) : String
          # U+2028/U+2029 are valid in JSON strings but are JS line terminators;
          # escaping them (as Go's encoding/json does) keeps the JSON-LD payload
          # parseable by stricter/older consumers embedding it in inline script.
          json.gsub('<', "\\u003c").gsub('>', "\\u003e").gsub('&', "\\u0026")
            .gsub('\u2028', "\\u2028").gsub('\u2029', "\\u2029")
        end

        # Coerce a `page.extra[key]` value to `Array(String)` regardless of whether
        # the parser produced `Array(String)` (all-strings case) or `Array(ExtraValue)`
        # (mixed case). Non-string elements are filtered out.
        private def extra_string_array(page : Models::Page, key : String) : Array(String)?
          case raw = page.extra[key]?
          when Array(String)
            raw
          when Array
            raw.compact_map { |v| v.as?(String) }
          end
        end

        # Read an array-of-tables `extra` value. A TOML `[[extra.faq]]` block (or
        # equivalent JSON/YAML array of objects) parses to Array(ExtraValue) whose
        # elements are Hash(String, ExtraValue); the flat-string helper above
        # discards those. Returns nil when the value isn't a non-empty hash array.
        private def extra_hash_array(page : Models::Page, key : String) : Array(Hash(String, Models::ExtraValue))?
          raw = page.extra[key]?
          return unless raw.is_a?(Array)
          out = raw.compact_map { |v| v.as?(Hash(String, Models::ExtraValue)) }
          out.empty? ? nil : out
        end

        private def extract_faq_items(page : Models::Page) : Array(NamedTuple(question: String, answer: String))
          items = [] of NamedTuple(question: String, answer: String)

          # Parse from page content: look for ## Q: ... / A: ... pattern
          # or from extra["faq"] if available as string pairs
          if faq_pairs = extra_string_array(page, "faq")
            # Pairs: ["Q1", "A1", "Q2", "A2"]
            faq_pairs.each_slice(2) do |pair|
              if pair.size == 2
                items << {question: pair[0], answer: pair[1]}
              end
            end
          end

          # Also check faq_questions / faq_answers parallel arrays
          if questions = extra_string_array(page, "faq_questions")
            if answers = extra_string_array(page, "faq_answers")
              # `zip` raises IndexError when `answers` is shorter; pair what
              # lines up and drop the unanswered tail.
              questions.zip?(answers).each do |q, a|
                items << {question: q, answer: a} if a
              end
            end
          end

          # Table-array form documented above: [[extra.faq]] with question/answer.
          if hash_items = extra_hash_array(page, "faq")
            hash_items.each do |h|
              q = h["question"]?.try(&.as?(String))
              a = h["answer"]?.try(&.as?(String))
              items << {question: q, answer: a} if q && a
            end
          end

          items
        end

        private def extract_howto_steps(page : Models::Page) : Array(NamedTuple(name: String, text: String))
          steps = [] of NamedTuple(name: String, text: String)

          if steps_pairs = extra_string_array(page, "howto_steps")
            # Pairs: ["Step Name", "Step Text", ...]
            steps_pairs.each_slice(2) do |pair|
              if pair.size == 2
                steps << {name: pair[0], text: pair[1]}
              end
            end
          end

          # Also check howto_names / howto_texts parallel arrays
          if names = extra_string_array(page, "howto_names")
            if texts = extra_string_array(page, "howto_texts")
              names.zip?(texts).each do |n, t|
                steps << {name: n, text: t} if t
              end
            end
          end

          # Table-array form documented above: [[extra.howto_steps]] name/text.
          if hash_steps = extra_hash_array(page, "howto_steps")
            hash_steps.each do |h|
              n = h["name"]?.try(&.as?(String))
              t = h["text"]?.try(&.as?(String))
              steps << {name: n, text: t} if n && t
            end
          end

          steps
        end
      end
    end
  end
end

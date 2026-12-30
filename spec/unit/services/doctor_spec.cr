require "../../spec_helper"
require "../../../src/services/doctor"

private def run_doctor(config_content : String, content_files = {} of String => String) : Array(Hwaro::Services::Issue)
  Dir.mktmpdir do |dir|
    config_path = File.join(dir, "config.toml")
    File.write(config_path, config_content)
    content_dir = File.join(dir, "content")
    unless content_files.empty?
      FileUtils.mkdir_p(content_dir)
      content_files.each do |name, body|
        FileUtils.mkdir_p(File.dirname(File.join(content_dir, name)))
        File.write(File.join(content_dir, name), body)
      end
    end
    doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path)
    doctor.run
  end
end

private def run_doctor_no_config(content_dir : String? = nil) : Array(Hwaro::Services::Issue)
  Dir.mktmpdir do |dir|
    doctor = Hwaro::Services::Doctor.new(
      content_dir: content_dir || File.join(dir, "content"),
      config_path: File.join(dir, "config.toml")
    )
    doctor.run
  end
end

private def base_config(extra = "")
  %(title = "My Site"\nbase_url = "https://example.com"\n#{extra})
end

describe Hwaro::Services::Doctor do
  describe "#run" do
    describe "config diagnostics" do
      it "reports missing config file as an error (build-blocking)" do
        issues = run_doctor_no_config
        issues.any? do |i|
          i.category == "config" &&
            i.message.includes?("not found") &&
            i.level == :error
        end.should be_true
      end

      it "warns when base_url is empty" do
        issues = run_doctor(%(title = "My Site"\n))
        issues.any?(&.message.includes?("base_url")).should be_true
      end

      it "warns when title is the config fallback" do
        issues = run_doctor(%(title = "Hwaro Site"\nbase_url = "https://example.com"\n))
        issues.any? { |i| i.id == "title-default" }.should be_true
      end

      # `hwaro init` writes "My Hwaro Site", never the internal fallback,
      # so checking only "Hwaro Site" meant the advisory never fired on a
      # real scaffolded site and the placeholder shipped to production.
      it "warns when title is still the scaffold placeholder" do
        issues = run_doctor(%(title = "My Hwaro Site"\nbase_url = "https://example.com"\n))
        issues.any? { |i| i.id == "title-default" }.should be_true
      end

      # Regression: the placeholder list was the literal
      # {"Hwaro Site", "My Hwaro Site"}, which exempted every
      # `--scaffold blog|docs|book` site — they ship "My Blog" / "My Docs" /
      # "My Book" and never got the nudge. Sourced from the registry now, so
      # a new scaffold joins the check without touching Doctor.
      it "warns for every built-in scaffold's placeholder title" do
        Hwaro::Services::Scaffolds::Registry.all.each do |scaffold|
          issues = run_doctor(%(title = "#{scaffold.config_title}"\nbase_url = "https://example.com"\n))
          issues.any? { |i| i.id == "title-default" }.should be_true
        end
      end

      it "does not warn when title is custom" do
        issues = run_doctor(base_config)
        issues.any? { |i| i.id == "title-default" }.should be_false
      end

      it "does not warn when feeds enabled with empty filename (uses runtime default)" do
        issues = run_doctor(base_config("\n[feeds]\nenabled = true\nfilename = \"\"\n"))
        issues.any?(&.message.includes?("feeds.filename")).should be_false
      end

      it "does not warn when feeds disabled" do
        issues = run_doctor(base_config("\n[feeds]\nenabled = false\n"))
        issues.any?(&.message.includes?("feeds.filename")).should be_false
      end

      it "warns on invalid sitemap changefreq" do
        issues = run_doctor(base_config("\n[sitemap]\nchangefreq = \"biweekly\"\n"))
        issues.any? { |i| i.message.includes?("changefreq") && i.message.includes?("biweekly") }.should be_true
      end

      it "does not warn on valid sitemap changefreq" do
        issues = run_doctor(base_config("\n[sitemap]\nchangefreq = \"daily\"\n"))
        issues.any?(&.message.includes?("changefreq")).should be_false
      end

      it "warns on sitemap priority out of range" do
        issues = run_doctor(base_config("\n[sitemap]\npriority = 1.5\n"))
        issues.any? { |i| i.message.includes?("priority") && i.message.includes?("out of range") }.should be_true
      end

      it "warns on duplicate taxonomy names" do
        issues = run_doctor(base_config("\n[[taxonomies]]\nname = \"tags\"\n\n[[taxonomies]]\nname = \"tags\"\n"))
        issues.any?(&.message.includes?("Duplicate taxonomy")).should be_true
      end

      it "does not warn on unique taxonomy names" do
        issues = run_doctor(base_config("\n[[taxonomies]]\nname = \"tags\"\n\n[[taxonomies]]\nname = \"categories\"\n"))
        issues.any?(&.message.includes?("Duplicate taxonomy")).should be_false
      end

      it "warns on invalid search format when search enabled" do
        issues = run_doctor(base_config("\n[search]\nenabled = true\nformat = \"invalid_format\"\n"))
        issues.any?(&.message.includes?("search.format")).should be_true
      end

      it "does not warn on valid search format" do
        issues = run_doctor(base_config("\n[search]\nenabled = true\nformat = \"fuse_json\"\n"))
        issues.any?(&.message.includes?("search.format")).should be_false
      end

      # The build and the UI guard downcase the format before use.
      it "does not warn on a valid search format written in another case" do
        issues = run_doctor(base_config("\n[search]\nenabled = true\nformat = \"Fuse_JSON\"\n"))
        issues.any?(&.message.includes?("search.format")).should be_false
      end

      it "reports error on invalid config TOML" do
        issues = run_doctor("invalid = [toml\n")
        issues.any? { |i| i.level == :error && i.message.includes?("parse") }.should be_true
      end

      # `default_language` must resolve to a `[languages.<code>]` block,
      # otherwise the multilingual pipeline silently falls through to
      # untranslated content with broken hreflang.
      it "warns when default_language has no matching [languages.<code>] block" do
        config = base_config(%(\ndefault_language = "ja"\n\n[languages.en]\nlanguage_name = "English"\nweight = 1\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "default-language-undefined" && i.message.includes?("\"ja\"") && i.message.includes?("en") }.should be_true
      end

      it "does not warn when default_language matches a defined language" do
        config = base_config(%(\ndefault_language = "en"\n\n[languages.en]\nlanguage_name = "English"\nweight = 1\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("default-language-undefined")).should be_false
      end

      it "skips default_language check when no [languages.*] are defined (single-language site)" do
        config = base_config(%(\ndefault_language = "ja"\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("default-language-undefined")).should be_false
      end

      # `markdown.math_engine` only renders for "katex" / "mathjax";
      # other strings silently produce no math output. The check is
      # gated on `math = true` because the field is a no-op otherwise.
      it "warns on invalid markdown.math_engine when math is enabled" do
        config = base_config(%(\n[markdown]\nmath = true\nmath_engine = "wolfram"\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "markdown-math-engine-invalid" && i.message.includes?("wolfram") }.should be_true
      end

      it "does not warn on invalid markdown.math_engine when math is disabled" do
        config = base_config(%(\n[markdown]\nmath = false\nmath_engine = "wolfram"\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("markdown-math-engine-invalid")).should be_false
      end

      it "does not warn on katex or mathjax math_engine" do
        ["katex", "mathjax"].each do |engine|
          config = base_config(%(\n[markdown]\nmath = true\nmath_engine = "#{engine}"\n))
          issues = run_doctor(config)
          issues.any?(&.id.==("markdown-math-engine-invalid")).should be_false
        end
      end

      # `[image_processing] enabled = true` with no widths is a silent
      # no-op: the image hook returns early and no srcset is generated.
      # Same "enabled but silently does nothing" class as math_engine.
      it "warns when image_processing is enabled but widths is empty" do
        config = base_config(%(\n[image_processing]\nenabled = true\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "image-processing-widths-empty" && i.level == :warning }.should be_true
      end

      it "does not warn when image_processing is enabled with widths set" do
        config = base_config(%(\n[image_processing]\nenabled = true\nwidths = [320, 640]\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("image-processing-widths-empty")).should be_false
      end

      it "does not warn when image_processing is disabled" do
        config = base_config(%(\n[image_processing]\nenabled = false\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("image-processing-widths-empty")).should be_false
      end

      # `Models::Config.load` silently coerces an unknown
      # `pwa.cache_strategy` back to "cache-first", so doctor reads the
      # raw TOML to surface what the user actually typed.
      it "warns on invalid pwa.cache_strategy when pwa enabled" do
        config = base_config(%(\n[pwa]\nenabled = true\ncache_strategy = "telepathic"\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "pwa-cache-strategy-invalid" && i.message.includes?("telepathic") }.should be_true
      end

      it "does not warn on valid pwa.cache_strategy values" do
        ["cache-first", "network-first", "stale-while-revalidate"].each do |strategy|
          config = base_config(%(\n[pwa]\nenabled = true\ncache_strategy = "#{strategy}"\n))
          issues = run_doctor(config)
          issues.any?(&.id.==("pwa-cache-strategy-invalid")).should be_false
        end
      end

      # Same shape for `pwa.display`: the manifest `display` member has four
      # valid values and browsers silently fall back to `browser` on
      # anything else, so a typo shipped a broken manifest with no signal.
      it "warns on invalid pwa.display when pwa enabled" do
        config = base_config(%(\n[pwa]\nenabled = true\ndisplay = "weird"\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "pwa-display-invalid" && i.message.includes?("weird") }.should be_true
      end

      it "does not warn on valid pwa.display values" do
        ["fullscreen", "standalone", "minimal-ui", "browser"].each do |display|
          config = base_config(%(\n[pwa]\nenabled = true\ndisplay = "#{display}"\n))
          issues = run_doctor(config)
          issues.any?(&.id.==("pwa-display-invalid")).should be_false
        end
      end

      # `[deployment].target` selects which `[[deployment.targets]]`
      # block `hwaro deploy` uses. Pointing at an undefined name fails
      # at runtime; surfacing it here saves an actual deploy attempt.
      it "warns when deployment.target references an undefined target" do
        config = base_config(%(\n[deployment]\ntarget = "doesnotexist"\n\n[[deployment.targets]]\nname = "prod"\nurl = "file://./out"\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "deployment-target-undefined" && i.message.includes?("doesnotexist") && i.message.includes?("prod") }.should be_true
      end

      it "does not warn when deployment.target matches a defined target" do
        config = base_config(%(\n[deployment]\ntarget = "prod"\n\n[[deployment.targets]]\nname = "prod"\nurl = "file://./out"\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("deployment-target-undefined")).should be_false
      end

      it "warns on inferred project Pages roots, with exceptions for user sites and custom domains" do
        Dir.mktmpdir do |dir|
          Process.run("git", %w[init --quiet], chdir: dir).success?.should be_true
          Process.run("git", %w[remote add publish https://example.net/example/docs.git], chdir: dir).success?.should be_true
          config_path = File.join(dir, "config.toml")
          doctor = Hwaro::Services::Doctor.new(config_path: config_path, content_dir: File.join(dir, "content"),
            templates_dir: File.join(dir, "templates"))
          cases = [
            {"github-pages", "git@github.com:Example/Docs.git", "https://example.github.io", "https://example.github.io/Docs"},
            {"codeberg-pages", "ssh://git@codeberg.org/example/notes.git", "https://example.codeberg.page", "https://example.codeberg.page/notes"},
            {"github-pages", "https://github.com/example/example.github.io.git", "https://example.github.io", nil},
            {"codeberg-pages", "git@codeberg.org:example/pages.git", "https://example.codeberg.page", nil},
            {"github-pages", "https://github.com/example/docs.git", "https://example.org", nil},
            {"github-pages", "https://github.com/example/docs.git", "https://other.github.io", nil},
            {"github-pages", "https://github.com/example/docs.git", "https://example.github.io/docs", nil},
            {"github-pages", "ssh://git@github.com:9999999999999999/example/docs.git", "https://example.github.io", nil},
            {"github-pages", "https://github.com/example/docs.git", "https://example:placeholder@example.github.io", nil},
          ]
          cases.each do |kind, remote, base_url, expected|
            Process.run("git", ["remote", "set-url", "--push", "publish", remote], chdir: dir).success?.should be_true
            File.write(config_path, <<-TOML)
              title = "Example"
              base_url = "#{base_url}"
              [deployment]
              target = "production"
              [[deployment.targets]]
              name = "local"
              url = "file://exported"
              [[deployment.targets]]
              name = "production"
              type = "#{kind}"
              remote = "publish"
              TOML
            issue = doctor.run.find { |finding| finding.id == "pages-base-url-project-path-missing" }
            if expected
              issue.not_nil!.message.should contain(expected)
              issue.not_nil!.level.should eq(:warning)
            else
              issue.should be_nil
            end
          end
        end
      end

      # `[related].taxonomies` referencing an undefined `[[taxonomies]]`
      # name makes the related-posts feature silently produce zero
      # matches — there's no other surface that flags this.
      it "warns when [related].taxonomies references an undefined taxonomy" do
        config = base_config(%(\n[related]\nenabled = true\ntaxonomies = ["nonexistent"]\n\n[[taxonomies]]\nname = "tags"\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "related-taxonomy-undefined" && i.message.includes?("nonexistent") && i.message.includes?("tags") }.should be_true
      end

      it "does not warn when [related].taxonomies matches a defined taxonomy" do
        config = base_config(%(\n[related]\nenabled = true\ntaxonomies = ["tags"]\n\n[[taxonomies]]\nname = "tags"\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("related-taxonomy-undefined")).should be_false
      end

      it "does not warn when [related] is disabled" do
        config = base_config(%(\n[related]\nenabled = false\ntaxonomies = ["nonexistent"]\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("related-taxonomy-undefined")).should be_false
      end

      # A `[[menus.*]]` entry's `parent` must reference another entry's
      # `identifier` in the SAME menu. A typo silently gets promoted to
      # root at build time with only a build-log warning.
      it "warns when a menu entry's parent references an undefined identifier" do
        config = base_config(%(\n[[menus.main]]\nname = "Posts"\nidentifier = "posts"\n\n[[menus.main]]\nname = "Orphan"\nparent = "nonexistent"\n))
        issues = run_doctor(config)
        issues.any? { |i| i.id == "menu-parent-undefined" && i.message.includes?("nonexistent") && i.message.includes?("main") }.should be_true
      end

      it "does not warn when a menu entry's parent matches a declared identifier" do
        config = base_config(%(\n[[menus.main]]\nname = "Posts"\nidentifier = "posts"\n\n[[menus.main]]\nname = "First Post"\nparent = "posts"\n))
        issues = run_doctor(config)
        issues.any?(&.id.==("menu-parent-undefined")).should be_false
      end

      it "validates a per-language menu override's parent references against its OWN identifiers" do
        config = base_config(%(\n[[menus.main]]\nname = "Posts"\nidentifier = "posts"\n\n[languages.ko]\nlanguage_name = "Korean"\n\n[[languages.ko.menus.main]]\nname = "orphan-ko"\nparent = "posts"\n))
        issues = run_doctor(config)
        # "posts" is a GLOBAL identifier, not one declared in the ko override
        # (a per-language menu set fully replaces the global one), so this
        # must still be flagged even though "posts" exists in config.menus.
        issues.any? { |i| i.id == "menu-parent-undefined" && i.message.includes?("languages.ko.menus.main") }.should be_true
      end
    end

    describe "config — base_url format" do
      # Scheme/host validity is enforced at `Config.load`, so bad URLs
      # surface as a `config-parse-error` rather than a style advisory
      # here. The doctor retains advisory checks for empty and
      # trailing-slash variants only.

      it "reports the load-time base_url error when scheme is missing" do
        issues = run_doctor(%(title = "My Site"\nbase_url = "example.com"\n))
        issues.any? { |i| i.id == "config-parse-error" && (i.message || "").includes?("Invalid base_url") }.should be_true
      end

      # A base_url naming an unset variable no longer fails config load (serve
      # and --base-url replace it), so doctor said "base_url is not set" about
      # a config that sets it, and never named the variable a build needs.
      it "names the unset variable a base_url refers to" do
        ENV.delete("HWARO_DOCTOR_UNSET_URL")
        issues = run_doctor(%(title = "My Site"\nbase_url = "${HWARO_DOCTOR_UNSET_URL}"\n))
        issue = issues.find { |i| i.id == "base-url-missing" }.should_not be_nil
        issue.message.should contain("HWARO_DOCTOR_UNSET_URL")
      end

      it "warns when base_url has trailing slash" do
        issues = run_doctor(%(title = "My Site"\nbase_url = "https://example.com/"\n))
        issues.any?(&.message.includes?("trailing slash")).should be_true
      end

      it "does not warn on proper base_url" do
        issues = run_doctor(base_config)
        issues.any?(&.message.includes?("trailing slash")).should be_false
        issues.any?(&.message.includes?("Invalid base_url")).should be_false
      end
    end

    describe "template diagnostics" do
      it "reports missing templates directory as an error (build-blocking)" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          issues.any? do |i|
            i.category == "template" && i.message.includes?("not found") && i.level == :error
          end.should be_true
        end
      end

      it "reports a missing page.html as an error" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          templates_dir = File.join(dir, "templates")
          FileUtils.mkdir_p(templates_dir)
          # Only create section.html, not page.html
          File.write(File.join(templates_dir, "section.html"), "<html>{{ content }}</html>")

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates_dir)
          issues = doctor.run
          tpl_issues = issues.select { |i| i.category == "template" }
          tpl_issues.any? { |i| i.message.includes?("page.html") && i.level == :error }.should be_true
          tpl_issues.any?(&.message.includes?("section.html")).should be_false
        end
      end

      # Sections render through `page` when `section` is absent — the build
      # does not fail, so this is advisory.
      it "reports a missing section.html as a warning" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          templates_dir = File.join(dir, "templates")
          FileUtils.mkdir_p(templates_dir)
          File.write(File.join(templates_dir, "page.html"), "<html>{{ content }}</html>")

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates_dir)
          tpl_issues = doctor.run.select { |i| i.category == "template" }
          tpl_issues.map { |i| {i.id, i.level} }.should eq([{"template-section-missing", :warning}])
        end
      end

      it "reports unclosed template block tags as errors (build-blocking)" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          templates_dir = File.join(dir, "templates")
          FileUtils.mkdir_p(templates_dir)
          File.write(File.join(templates_dir, "page.html"), "{% if true %}hello")
          File.write(File.join(templates_dir, "section.html"), "<html></html>")

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates_dir)
          issues = doctor.run
          issues.any? do |i|
            i.id == "template-syntax-error" && i.level == :error && (i.file || "").ends_with?("page.html")
          end.should be_true
        end
      end

      it "catches reordered end-before-start (no longer fooled by balanced counts)" do
        # Previously the regex check counted opens vs closes; a swapped
        # `{% endif %}{% if true %}` pair had matching counts but is
        # still a syntax error — which Crinja's parser rejects.
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          templates_dir = File.join(dir, "templates")
          FileUtils.mkdir_p(templates_dir)
          File.write(File.join(templates_dir, "page.html"), "{% endif %}hello{% if true %}")
          File.write(File.join(templates_dir, "section.html"), "<html></html>")

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates_dir)
          issues = doctor.run
          issues.any? { |i| i.id == "template-syntax-error" && i.level == :error }.should be_true
        end
      end

      it "catches paired tags beyond if/for/block/macro (e.g. raw)" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          templates_dir = File.join(dir, "templates")
          FileUtils.mkdir_p(templates_dir)
          # `{% raw %}` is a Jinja paired tag; the regex check ignored it.
          File.write(File.join(templates_dir, "page.html"), "{% raw %}{{ literal }}")
          File.write(File.join(templates_dir, "section.html"), "<html></html>")

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates_dir)
          issues = doctor.run
          issues.any? { |i| i.id == "template-syntax-error" && i.level == :error }.should be_true
        end
      end

      # The build's shortcode pass expands closed block shortcodes before
      # Crinja parses the layout; every other unknown tag fails the build
      # with Crinja's "no tag with name" error, so doctor must report it.
      describe "unknown tags" do
        syntax_errors = ->(page : String) do
          Dir.mktmpdir do |dir|
            config_path = File.join(dir, "config.toml")
            File.write(config_path, base_config)
            templates_dir = File.join(dir, "templates")
            FileUtils.mkdir_p(templates_dir)
            File.write(File.join(templates_dir, "page.html"), page)
            File.write(File.join(templates_dir, "section.html"), "{{ content }}")

            doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates_dir)
            doctor.run.select(&.category.==("template"))
          end
        end

        [
          %({% alert(type="info") %}x{% end %}),
          %({% alert type="info" %}x{% endalert %}),
          %({% alert %}x{% end alert %}),
        ].each do |page|
          it "tolerates a closed block shortcode: #{page}" do
            syntax_errors.call(page).should be_empty
          end
        end

        [
          %({% includ "footer.html" %}),
          %({% alert(type="info") %}x),
          %({% includ "footer.html" %}{% alert(type="info") %}x{% end %}),
        ].each do |page|
          it "reports an unknown tag the build cannot expand: #{page}" do
            issues = syntax_errors.call(page)
            issues.map(&.id).should eq(["template-syntax-error"])
            issues.first.message.should contain("no tag with name")
          end
        end
      end

      it "no template warnings when all valid" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          templates_dir = File.join(dir, "templates")
          FileUtils.mkdir_p(templates_dir)
          File.write(File.join(templates_dir, "page.html"), "{% if true %}hello{% endif %}")
          File.write(File.join(templates_dir, "section.html"), "{{ content }}")

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates_dir)
          issues = doctor.run
          tpl_issues = issues.select { |i| i.category == "template" }
          tpl_issues.should be_empty
        end
      end
    end

    describe "missing config sections" do
      it "reports missing config sections" do
        # Minimal config with no sections
        issues = run_doctor(%(title = "My Site"\nbase_url = "https://example.com"))
        missing_issues = issues.select { |i| i.category == "config_missing" }
        missing_issues.should_not be_empty

        # Should mention non-optional sections like [markdown], [sitemap]
        # (niche/optional sections like [robots], [pwa], [amp] are skipped in
        # normal doctor output because `doctor --fix` (without --full/--approve)
        # won't add them either; users opt-in explicitly).
        messages = missing_issues.map(&.message)
        messages.any?(&.includes?("[markdown]")).should be_true
        messages.any?(&.includes?("[sitemap]")).should be_true
      end

      it "does not report niche optional sections (pwa/amp/etc) that --fix won't auto-add" do
        # Without this skip, a freshly-scaffolded `bare` site would flag
        # 8 'info' rows for sections that the recommended fix path won't
        # actually add. Stay silent — users opt in by configuring them.
        issues = run_doctor(%(title = "My Site"\nbase_url = "https://example.com"))
        missing_issues = issues.select { |i| i.category == "config_missing" }
        messages = missing_issues.map(&.message)
        messages.any?(&.includes?("[pwa]")).should be_false
        messages.any?(&.includes?("[amp]")).should be_false
        messages.any?(&.includes?("[build]")).should be_false
        messages.any?(&.includes?("[menus]")).should be_false
      end

      it "does not report og.auto_image (optional sub-section) even when [og] exists" do
        config = <<-TOML
          title = "My Site"
          base_url = "https://example.com"
          [og]
          default_image = "/img.png"
          TOML
        issues = run_doctor(config)
        missing_issues = issues.select { |i| i.category == "config_missing" }
        missing_issues.any?(&.message.includes?("[og.auto_image]")).should be_false
      end

      it "does not report og.auto_image when [og] itself is missing" do
        issues = run_doctor(%(title = "My Site"\nbase_url = "https://example.com"))
        missing_issues = issues.select { |i| i.category == "config_missing" }
        missing_issues.none?(&.message.includes?("[og.auto_image]")).should be_true
      end

      it "does not report sections that exist" do
        config = <<-TOML
          title = "My Site"
          base_url = "https://example.com"
          [pwa]
          enabled = false
          [amp]
          enabled = false
          TOML
        issues = run_doctor(config)
        missing_issues = issues.select { |i| i.category == "config_missing" }

        missing_issues.none?(&.message.includes?("[pwa]")).should be_true
        missing_issues.none?(&.message.includes?("[amp]")).should be_true
      end

      it "does not report commented-out sections as missing" do
        config = <<-TOML
          title = "My Site"
          base_url = "https://example.com"
          # [pwa]
          # enabled = true
          # [amp]
          # enabled = true
          TOML
        issues = run_doctor(config)
        missing_issues = issues.select { |i| i.category == "config_missing" }

        missing_issues.none?(&.message.includes?("[pwa]")).should be_true
        missing_issues.none?(&.message.includes?("[amp]")).should be_true
      end

      it "does not report commented-out sub-sections as missing" do
        config = <<-TOML
          title = "My Site"
          base_url = "https://example.com"
          [og]
          default_image = "/img.png"
          # [og.auto_image]
          # enabled = true
          TOML
        issues = run_doctor(config)
        missing_issues = issues.select { |i| i.category == "config_missing" }
        missing_issues.none?(&.message.includes?("[og.auto_image]")).should be_true
      end

      it "does not report og.auto_image when it exists" do
        config = <<-TOML
          title = "My Site"
          base_url = "https://example.com"
          [og]
          default_image = "/img.png"
          [og.auto_image]
          enabled = false
          TOML
        issues = run_doctor(config)
        missing_issues = issues.select { |i| i.category == "config_missing" }
        missing_issues.none?(&.message.includes?("[og.auto_image]")).should be_true
      end

      it "suggests --full in issue messages" do
        issues = run_doctor(%(title = "My Site"\nbase_url = "https://example.com"))
        missing_issues = issues.select { |i| i.category == "config_missing" }
        # Current messages guide users to `hwaro doctor --full` (or --approve)
        # for section recommendations; plain --fix only does value corrections.
        missing_issues.all?(&.message.includes?("--full")).should be_true
      end
    end

    describe "#fix_config" do
      it "appends missing sections to config.toml" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          # In the new model, plain fix_config() does not add sections by default.
          # Use approve_sections: true to request them.
          added = doctor.fix_config(approve_sections: true).sections_added

          added.should_not be_empty
          added.should contain("pwa")
          added.should contain("amp")

          content = File.read(config_path)
          content.should contain("[pwa]")
          content.should contain("[amp]")
        end
      end

      it "appends og.auto_image when [og] exists but sub-section missing" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n[og]\ndefault_image = "/img.png"\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          added = doctor.fix_config(approve_sections: true).sections_added

          added.should contain("og.auto_image")

          content = File.read(config_path)
          content.should contain("[og.auto_image]")
        end
      end

      # An unquoted placeholder is documented ("numbers and booleans work")
      # and is only TOML once substituted, which `Config.load` does first.
      it "handles unquoted environment placeholders like Config.load does" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config("[pagination]\nenabled = true\nper_page = ${HWARO_DOCTOR_SPEC_UNSET_PER_PAGE:-10}\n"))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          doctor.run.map(&.id).should contain("missing-config-og")
          summary = doctor.fix_config(approve_sections: true)
          summary.sections_added.should contain("og")
          File.read(config_path).should contain("per_page = ${HWARO_DOCTOR_SPEC_UNSET_PER_PAGE:-10}\n")
        end
      end

      it "does not duplicate existing sections" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n[pwa]\nenabled = false\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          added = doctor.fix_config.sections_added

          added.should_not contain("pwa")
        end
      end

      it "adds recommended sections only when approve_sections is true" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)

          # Default (plain --fix): should not add optional sections
          added_default = doctor.fix_config.sections_added
          added_default.should be_empty

          # With approve_sections: true (--approve or --full)
          added = doctor.fix_config(approve_sections: true).sections_added
          added.should contain("search")
          added.should contain("pagination")
          added.should contain("pwa") # now included when explicitly approved
        end
      end

      it "raises HwaroError(HWARO_E_CONFIG) when config.toml is missing" do
        Dir.mktmpdir do |dir|
          # No config.toml at all.
          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: File.join(dir, "config.toml"))
          err = expect_raises(Hwaro::HwaroError) { doctor.fix_config }
          err.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)
          (err.message || "").should contain("not found")
        end
      end

      it "raises HwaroError(HWARO_E_CONFIG) when config.toml has TOML parse errors" do
        # Refuses to --fix a broken config rather than silently saying
        # "up to date" (the old behaviour from the bare-rescue return).
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "Ok"\nbroken = = \n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          err = expect_raises(Hwaro::HwaroError) { doctor.fix_config }
          err.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)
          (err.message || "").downcase.should contain("parse error")
          (err.hint || "").should contain("'hwaro doctor'")

          # And the broken input is NOT modified — no half-append.
          File.read(config_path).should eq(%(title = "Ok"\nbroken = = \n))
        end
      end

      it "writes atomically via a temp file so a concurrent reader never sees a partial config" do
        # With the new model, plain fix_config() does not add sections by default.
        # Use approve_sections: true to test the section-adding path atomically.
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config(approve_sections: true)
          summary.sections_added.should_not be_empty

          File.exists?("#{config_path}.hwaro-tmp").should be_false
          text = File.read(config_path)
          text.should contain(%(title = "My Site"))
          # At least one recommended section should have been appended
          text.should match(/\[pwa\]|\[search\]|\[feeds\]/)
        end
      end

      it "trims trailing slash from base_url as a value fix" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com/"\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config
          summary.value_fixes.any? { |f| f.field == "base_url" && f.before.ends_with?("/") && !f.after.ends_with?("/") }.should be_true

          File.read(config_path).should contain(%(base_url = "https://example.com"))
          File.read(config_path).should_not contain(%(base_url = "https://example.com/"))
        end
      end

      it "clamps out-of-range sitemap.priority as a value fix" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "S"\nbase_url = "https://example.com"\n[sitemap]\npriority = 1.5\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config
          summary.value_fixes.any? { |f| f.field == "sitemap.priority" && f.after == "1.0" }.should be_true

          File.read(config_path).should contain("priority = 1.0")
        end
      end

      it "leaves files untouched in dry-run and reports the planned fix" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          original = %(title = "S"\nbase_url = "https://example.com/"\n)
          File.write(config_path, original)

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config(dry_run: true)
          summary.dry_run.should be_true
          summary.value_fixes.any? { |f| f.field == "base_url" }.should be_true

          # File contents must be byte-identical when dry-running.
          File.read(config_path).should eq(original)
        end
      end

      # Regression: the header tracker only matched `[name]` headers, so a
      # `[[array.of.tables]]` header after `[sitemap]` did not reset the
      # in-sitemap state and `--fix` clamped priority keys belonging to
      # completely unrelated tables — silent corruption of user data.
      it "does not clamp priority keys in unrelated [[array-of-tables]] after [sitemap]" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          original = %(title = "S"\nbase_url = "https://example.com"\n\n[sitemap]\nchangefreq = "weekly"\n\n[[taxonomies]]\nname = "tags"\npriority = 2\n)
          File.write(config_path, original)

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config
          summary.value_fixes.should be_empty
          File.read(config_path).should eq(original)
        end
      end

      it "clamps sitemap.priority when the [sitemap] header carries a trailing comment" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "S"\nbase_url = "https://example.com"\n\n[sitemap] # sitemap tuning\npriority = 5.0\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config
          summary.value_fixes.any? { |f| f.field == "sitemap.priority" && f.after == "1.0" }.should be_true
          File.read(config_path).should contain("priority = 1.0")
        end
      end

      it "clamps a top-level dotted sitemap.priority key" do
        # `sitemap.priority = N` above the first table header is the same
        # config value as `[sitemap] priority = N`; doctor's advisory fires
        # on it, so --fix must be able to repair it too.
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "S"\nbase_url = "https://example.com"\nsitemap.priority = 3.0\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config
          summary.value_fixes.any? { |f| f.field == "sitemap.priority" && f.after == "1.0" }.should be_true
          File.read(config_path).should contain("sitemap.priority = 1.0")
        end
      end

      it "does not clamp a dotted sitemap.priority spelling below a table header" do
        # After a header, `sitemap.priority` names `<table>.sitemap.priority`,
        # which is not the sitemap config value.
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          original = %(title = "S"\nbase_url = "https://example.com"\n\n[extra]\nsitemap.priority = 3.0\n)
          File.write(config_path, original)

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          doctor.fix_config.value_fixes.should be_empty
          File.read(config_path).should eq(original)
        end
      end

      it "clamps a negative sitemap.priority up to 0.0" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "S"\nbase_url = "https://example.com"\n[sitemap]\npriority = -0.5\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config
          summary.value_fixes.any? { |f| f.field == "sitemap.priority" && f.after == "0.0" }.should be_true
          File.read(config_path).should contain("priority = 0.0")
        end
      end

      it "trims trailing slash from a single-quoted (TOML literal string) base_url" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "S"\nbase_url = 'https://example.com/'\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config
          summary.value_fixes.any? { |f| f.field == "base_url" }.should be_true
          File.read(config_path).should contain(%(base_url = 'https://example.com'))
        end
      end

      # Regression: the commented [menus] snippet only contains
      # `# [[menus.main]]` lines (no `# [menus]` header), which neither the
      # missing-section scan nor the duplicate guard recognized — so every
      # approve run re-reported "menus" as missing and appended the snippet
      # again, growing config.toml forever.
      it "is idempotent: a second approve_sections run adds nothing" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          doctor.fix_config(approve_sections: true).sections_added.should_not be_empty
          after_first = File.read(config_path)

          doctor.fix_config(approve_sections: true).sections_added.should be_empty
          File.read(config_path).should eq(after_first)
        end
      end

      it "preserves file permissions when rewriting config.toml" do
        posix_only!("Windows has no POSIX permission bits")
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "S"\nbase_url = "https://example.com/"\n))
          File.chmod(config_path, 0o600)

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          doctor.fix_config.value_fixes.should_not be_empty
          (File.info(config_path).permissions.value & 0o777).should eq(0o600)
        end
      end

      it "does not apply value fixes when apply_value_fixes is false (bare --approve)" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "S"\nbase_url = "https://example.com/"\n))

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          summary = doctor.fix_config(approve_sections: true, apply_value_fixes: false)
          summary.value_fixes.should be_empty
          summary.sections_added.should_not be_empty
          # The trailing slash must survive — --approve only adds sections.
          File.read(config_path).should contain(%(base_url = "https://example.com/"))
        end
      end

      it "returns empty when nothing is missing" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          # Synthesize a config that lists every known top-level section
          # and each known sub-section exactly once, in an order that's
          # valid TOML (sub-sections right after their parents). Previous
          # versions of this spec duplicated `[og]` which happened to
          # parse under a bare `rescue` that swallowed errors — now
          # `fix_config` surfaces parse errors as HwaroError.
          sub_children_by_parent = Hash(String, Array(String)).new { |h, k| h[k] = [] of String }
          Hwaro::Services::ConfigSnippets::SUB_SECTION_REGISTRY.each_key do |parent, child|
            sub_children_by_parent[parent] << child
          end

          body = String.build do |str|
            str << %(title = "My Site"\n)
            str << %(base_url = "https://example.com"\n)
            Hwaro::Services::ConfigSnippets::SECTION_REGISTRY.each_key do |key|
              str << "[#{key}]\n"
              sub_children_by_parent[key]?.try &.each do |child|
                str << "[#{key}.#{child}]\n"
              end
            end
          end
          File.write(config_path, body)

          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
          added = doctor.fix_config.sections_added
          added.should be_empty
        end
      end
    end

    describe "ignore rules" do
      it "suppresses issues matching ignore list" do
        config = %(title = "Hwaro Site"\nbase_url = "https://example.com"\n[doctor]\nignore = ["title-default"]\n)
        issues = run_doctor(config)
        issues.any? { |i| i.id == "title-default" }.should be_false
      end

      it "does not suppress issues not in ignore list" do
        config = %(title = "Hwaro Site"\nbase_url = "https://example.com"\n[doctor]\nignore = ["base-url-missing"]\n)
        issues = run_doctor(config)
        issues.any? { |i| i.id == "title-default" }.should be_true
      end

      it "works with empty ignore list" do
        config = %(title = "Hwaro Site"\nbase_url = "https://example.com"\n[doctor]\nignore = []\n)
        issues = run_doctor(config)
        issues.any? { |i| i.id == "title-default" }.should be_true
      end

      it "suppresses issues by id" do
        config = base_config("\n[doctor]\nignore = [\"title-default\"]\n")
        issues = run_doctor(config)
        issues.any? { |i| i.id == "title-default" }.should be_false
      end

      it "refuses to suppress :error-level issues even if listed" do
        # template-required-missing is :error and would fail `hwaro build`;
        # adding it to the ignore list must NOT make it disappear from doctor.
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config("\n[doctor]\nignore = [\"template-required-missing\"]\n"))
          templates_dir = File.join(dir, "templates")
          FileUtils.mkdir_p(templates_dir) # exists but empty
          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: templates_dir,
          )
          issues = doctor.run
          issues.any? { |i| i.id == "template-required-missing" && i.level == :error }.should be_true
        end
      end
    end

    describe "directory structure (recursive)" do
      it "flags nested section directories that are missing _index.md" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          # blog/ has _index, blog/2024/ does not but does contain content
          FileUtils.mkdir_p(File.join(content_dir, "blog", "2024"))
          File.write(File.join(content_dir, "blog", "_index.md"), "+++\ntitle = \"Blog\"\n+++\n")
          File.write(File.join(content_dir, "blog", "2024", "post.md"), "+++\ntitle = \"Post\"\ndate = \"2024-01-01\"\ndescription = \"\"\n+++\n")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          issues.any? { |i| i.id == "structure-missing-index" && i.message.includes?("blog/2024/") }.should be_true
        end
      end

      it "does not flag asset-only directories (no markdown underneath)" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(File.join(content_dir, "blog", "images"))
          File.write(File.join(content_dir, "blog", "_index.md"), "+++\ntitle = \"Blog\"\n+++\n")
          File.write(File.join(content_dir, "blog", "images", "hero.png"), "fake png")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          # no warning for blog/images even though it has no _index.md
          issues.any? { |i| i.id == "structure-missing-index" && i.message.includes?("images") }.should be_false
        end
      end

      it "skips symlinked directories instead of recursing into a symlink cycle" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(File.join(content_dir, "notes", "2024"))
          File.write(File.join(content_dir, "notes", "2024", "post.md"), "+++\ntitle = \"Post\"\n+++\n")
          # `notes/shared -> ..` closes a cycle: the walk followed it and only
          # stopped at MAXSYMLINKS, where File.info? raises ELOOP straight out
          # of `doctor` — a raw filesystem error and zero diagnostics.
          File.symlink("..", File.join(content_dir, "notes", "shared"))

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          # The normal report still lands: notes/2024 has content but no _index.md.
          issues.any? { |i| i.id == "structure-missing-index" && i.message.includes?("notes/2024/") }.should be_true
          issues.any?(&.message.includes?("shared")).should be_false
        end
      end
    end

    describe "directory structure" do
      it "distinguishes a distant ancestor from the parent of a bundle" do
        files = {"guides/topic/bundle/index.md" => "Page", "guides/photo.jpg" => "image",
                 "guides/topic/images/picture.jpg" => "image", "private/_parts/page.md" => "Part"}
        issues = run_doctor(base_config, files)
        missing = issues.select { |issue| issue.id == "structure-missing-index" }
        missing.map { |issue| File.basename(issue.file.not_nil!) }.sort!.should eq %w[private topic]
      end

      it "refreshes section candidates on each run" do
        Dir.mktmpdir do |dir|
          config = File.join(dir, "config.toml")
          File.write(config, base_config)
          root = File.join(dir, "content")
          folder = File.join(root, "news")
          FileUtils.mkdir_p(folder)
          doctor = Hwaro::Services::Doctor.new(content_dir: root, config_path: config)
          File.write(File.join(folder, "index.md"), "Bundle")
          doctor.run.any? { |issue| issue.id == "structure-missing-index" }.should be_false
          File.write(File.join(folder, "Story.MD"), "Page")
          doctor.run.count { |issue| issue.id == "structure-missing-index" }.should eq(1)
          File.write(File.join(folder, "_index.md"), "Section")
          doctor.run.any? { |issue| issue.id == "structure-missing-index" }.should be_false
        end
      end

      # Versioned docs forbid `docs/_index.md` beside `docs/v1` + `docs/v2`
      # under `latest_at_root` (it collides with the latest root), so doctor
      # must not ask for one.
      it "does not ask for an _index.md in a [[versions.list]] parent" do
        issues = run_doctor(base_config + %(\n[[versions.list]]\nname = "v2"\npath = "docs/v2"\nlatest = true\n\n[[versions.list]]\nname = "v1"\npath = "docs/v1"\n),
          {"docs/v2/_index.md" => "+++\ntitle = \"V2\"\n+++\n", "docs/v2/install.md" => "+++\ntitle = \"I\"\n+++\n",
           "docs/v1/_index.md" => "+++\ntitle = \"V1\"\n+++\n", "docs/v1/install.md" => "+++\ntitle = \"I\"\n+++\n",
           "guides/a/b.md" => "+++\ntitle = \"B\"\n+++\n"})
        missing = issues.select { |i| i.id == "structure-missing-index" }.map(&.message)
        missing.any?(&.includes?("docs/")).should be_false
        missing.any?(&.includes?("guides/")).should be_true
      end

      # gh#891: `tags/<term>/_index.md` decorates a generated term page, and
      # the build generates `/tags/` itself.
      it "does not ask for an _index.md in a taxonomy directory holding term files" do
        issues = run_doctor(base_config + %(\n[[taxonomies]]\nname = "tags"\n),
          {"tags/rust/_index.md" => "+++\ntitle = \"Rust\"\n+++\n", "tags/go/_index.md" => "+++\ntitle = \"Go\"\n+++\n",
           "post.md" => "+++\ntitle = \"P\"\ntags = [\"rust\", \"go\"]\n+++\n",
           "guides/a/b.md" => "+++\ntitle = \"B\"\n+++\n"})
        missing = issues.select { |i| i.id == "structure-missing-index" }.map(&.message)
        missing.any?(&.includes?("tags/")).should be_false
        missing.any?(&.includes?("guides/")).should be_true
      end

      # `[content] ignore`: an ignored post puts no term page up, so its
      # term's file is an ordinary section, which doctor notes. The term
      # exists (on the ignored post), so the advice is not to rename.
      it "reads term files over the ignore-aware page set" do
        config = base_config + %(\n[[taxonomies]]\nname = "tags"\n\n[content]\nignore = ["hidden.md"]\n)
        files = {"tags/go/_index.md" => "+++\ntitle = \"Go\"\n+++\n",
                 "hidden.md"         => "+++\ntitle = \"H\"\ntags = [\"go\"]\n+++\n"}
        run_doctor(config, files).select { |i| i.id == "taxonomy-term-file-unmatched" }.map(&.message).should eq(
          ["No term page /tags/go/ is generated: no published page in this file's language carries that term, so it publishes as an ordinary section"])
      end

      it "counts cascaded terms when deciding a file describes a term page" do
        issues = run_doctor(base_config + %(\n[[taxonomies]]\nname = "tags"\n),
          {"tags/rust/_index.md" => "+++\ntitle = \"Rust\"\n+++\n",
           "posts/_index.md"     => "+++\ntitle = \"Posts\"\n[cascade]\ntags = [\"rust\"]\n+++\n",
           "posts/a.md"          => "+++\ntitle = \"A\"\n+++\n"})
        issues.any? { |i| i.id == "taxonomy-term-file-unmatched" }.should be_false
      end

      # The build always generates `/tags/` and replaces an authored
      # `tags/_index.md` (warning), so doctor never asks for one; a section
      # under it no term page takes gets a note instead.
      it "never asks for an _index.md in a taxonomy directory and notes stray term files" do
        issues = run_doctor(base_config + %(\n[[taxonomies]]\nname = "tags"\n\n[[taxonomies]]\nname = "authors"\n),
          {"tags/rust/_index.md" => "+++\ntitle = \"Rust\"\n+++\n", "tags/rustlang/_index.md" => "+++\ntitle = \"Typo\"\n+++\n",
           "tags/moved/_index.md" => "+++\ntitle = \"Moved\"\npath = \"elsewhere\"\n+++\n",
           "tags/wip/_index.md" => "+++\ntitle = \"WIP\"\n+++\n", "draft.md" => "+++\ntitle = \"D\"\ndraft = true\ntags = [\"wip\"]\n+++\n",
           "tags/rust/notes.md" => "+++\ntitle = \"N\"\n+++\n",
           "authors/a/b.md" => "+++\ntitle = \"B\"\n+++\n",
           "post.md" => "+++\ntitle = \"P\"\ntags = [\"rust\"]\n+++\n"})
        missing = issues.select { |i| i.id == "structure-missing-index" }.map(&.message)
        missing.any? { |m| m.ends_with?(": tags/") || m.ends_with?(": authors/") }.should be_false
        notes = issues.select { |i| i.id == "taxonomy-term-file-unmatched" }.to_h { |i| {Path[i.file.to_s].parts.last(3).join("/"), i.message} }
        notes.keys.sort!.should eq(["tags/rustlang/_index.md", "tags/wip/_index.md"])
        notes["tags/rustlang/_index.md"].should eq("Matches no term page of taxonomy tags: no page carries a term with the URL slug \"rustlang\", so it publishes as an ordinary section; name its directory after the term's URL slug (/tags/<slug>/) to describe that term page")
        notes["tags/wip/_index.md"].should eq("No term page /tags/wip/ is generated: no published page in this file's language carries that term, so it publishes as an ordinary section")
      end

      it "leaves a term-directory section a [permalinks] rule moves alone" do
        issues = run_doctor(base_config + %(\n[permalinks]\n"tags" = "/topics/"\n\n[[taxonomies]]\nname = "tags"\n),
          {"tags/rustlang/_index.md" => "+++\ntitle = \"Moved\"\n+++\n",
           "post.md"                 => "+++\ntitle = \"P\"\ntags = [\"rust\"]\n+++\n"})
        issues.any? { |i| i.id == "taxonomy-term-file-unmatched" }.should be_false
      end

      it "reports info when section dir missing _index.md" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(File.join(content_dir, "blog"))
          File.write(File.join(content_dir, "blog", "post.md"), "+++\ntitle = \"Post\"\ndate = \"2024-01-01\"\ndescription = \"A post\"\n+++\n")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          issues.any? { |i| i.category == "structure" && i.message.includes?("_index.md") }.should be_true
        end
      end

      it "no structure warning when _index.md exists" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(File.join(content_dir, "blog"))
          File.write(File.join(content_dir, "blog", "_index.md"), "+++\ntitle = \"Blog\"\n+++\n")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          issues.any? { |i| i.category == "structure" && i.message.includes?("_index.md") }.should be_false
        end
      end
    end

    describe "content front matter diagnostics" do
      # Scans each `.md` / `.markdown` file with the same parser the
      # builder uses so doctor catches `HWARO_E_CONTENT`-class issues
      # before `hwaro build` runs.

      it "reports malformed TOML front matter as a content error" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(content_dir)
          File.write(File.join(content_dir, "bad.md"), "+++\ntitle = \"Unclosed\n+++\nbody\n")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          matching = issues.select do |i|
            i.category == "content" &&
              i.id == "content-frontmatter-invalid" &&
              i.level == :error
          end
          matching.should_not be_empty
          (matching.first.file || "").should contain("bad.md")
        end
      end

      it "reports malformed YAML front matter as a content error" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(content_dir)
          File.write(File.join(content_dir, "bad-yaml.md"), "---\ntitle: \"Unclosed\n---\nbody\n")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          issues.any? do |i|
            i.category == "content" && i.level == :error && (i.file || "").includes?("bad-yaml.md")
          end.should be_true
        end
      end

      it "does not report anything for a clean scaffold" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(content_dir)
          File.write(File.join(content_dir, "index.md"), "+++\ntitle = \"Home\"\n+++\nbody\n")
          File.write(File.join(content_dir, "about.md"), "---\ntitle: About\n---\nbody\n")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          issues.any? { |i| i.category == "content" }.should be_false
        end
      end

      it "warns when [og] default_image path does not exist under static/" do
        # Regression for https://github.com/hahwul/hwaro/issues/489
        # The path-shaped fields in `config.toml` (`[og] default_image`,
        # `[og.auto_image] logo`, `[pwa] icons`, `[pwa] offline_page`)
        # used to slip past doctor unchecked. A typoed image path would
        # only surface when the build emitted a 404 in production.
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[og]\ndefault_image = "/images/og-default.png"\n))
          # No `static/images/og-default.png` exists.
          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? do |i|
              i.id == "config-path-missing" &&
                i.message.includes?("default_image") &&
                i.message.includes?("/images/og-default.png")
            end.should be_true
          end
        end
      end

      # The PNG renderer opens the logo as a project-relative file; a
      # static-relative `logo.png` was accepted here and silently dropped
      # from every generated image.
      it "warns for an [og.auto_image] logo the PNG renderer cannot open" do
        Dir.mktmpdir do |dir|
          static_dir = File.join(dir, "static")
          FileUtils.mkdir_p(static_dir)
          File.write(File.join(static_dir, "logo.png"), "fake png")
          config_path = File.join(dir, "config.toml")
          doctor = ->(logo : String) do
            File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[og.auto_image]\nenabled = true\nformat = "png"\nlogo = "#{logo}"\n))
            Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path,
              templates_dir: File.join(dir, "templates"), static_dir: static_dir).run
              .any? { |i| i.id == "config-path-missing" && i.message.includes?("logo") }
          end
          Dir.cd(dir) do
            doctor.call("logo.png").should be_true
            doctor.call("/logo.png").should be_true
            doctor.call("static/logo.png").should be_false
          end
        end
      end

      it "does not warn when [og] default_image points to a real file" do
        Dir.mktmpdir do |dir|
          static_dir = File.join(dir, "static")
          FileUtils.mkdir_p(File.join(static_dir, "images"))
          File.write(File.join(static_dir, "images", "og.png"), "fake png")

          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[og]\ndefault_image = "/images/og.png"\n))

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: static_dir,
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? { |i| i.id == "config-path-missing" }.should be_false
          end
        end
      end

      it "warns for missing [pwa] icons paths" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, <<-TOML)
            title = "T"
            base_url = "http://x"
            [pwa]
            enabled = true
            icons = ["static/icon-192.png", "static/icon-512.png"]
            TOML

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            missing = issues.select { |i| i.id == "config-path-missing" && i.message.includes?("[pwa] icons") }
            missing.size.should eq(2)
          end
        end
      end

      # `[pwa] offline_page` / `precache_urls` are routes, not just static
      # files: `/about/` builds to `public/about/index.html` from
      # `content/about.md`. Resolving against `static/` alone produced a
      # spurious "file not found" for valid routes.
      it "does not warn on a [pwa] offline_page route backed by a content file" do
        Dir.mktmpdir do |dir|
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(content_dir)
          File.write(File.join(content_dir, "about.md"), "+++\ntitle = \"About\"\n+++\n")

          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[pwa]\nenabled = true\noffline_page = "/about/"\n))

          doctor = Hwaro::Services::Doctor.new(
            content_dir: content_dir,
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? { |i| i.id == "config-path-missing" && i.message.includes?("offline_page") }.should be_false
          end
        end
      end

      it "does not warn on a [pwa] precache route backed by a built public page" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[pwa]\nenabled = true\nprecache_urls = ["/blog/"]\n))

          # No content source, but the built output page exists.
          FileUtils.mkdir_p(File.join(dir, "public", "blog"))
          File.write(File.join(dir, "public", "blog", "index.html"), "<html></html>")

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? { |i| i.id == "config-path-missing" && i.message.includes?("precache") }.should be_false
          end
        end
      end

      it "resolves a percent-encoded [pwa] precache asset like the build does" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[pwa]\nenabled = true\nprecache_urls = ["/a%20b.css"]\n))
          FileUtils.mkdir_p(File.join(dir, "static"))
          File.write(File.join(dir, "static", "a b.css"), "body{}")

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? { |i| i.id == "config-path-missing" && i.message.includes?("precache") }.should be_false
          end
        end
      end

      it "still warns on a genuinely-missing [pwa] precache asset (non-route path)" do
        # Route-style values (trailing slash / no extension) are produced at
        # build time and can't be validated pre-build, so doctor stays quiet on
        # them and lets the authoritative build-time precache check catch misses.
        # An asset-style path that resolves nowhere is still flagged here.
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[pwa]\nenabled = true\nprecache_urls = ["/ghost.png"]\n))

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? do |i|
              i.id == "config-path-missing" &&
                i.message.includes?("precache_urls") &&
                i.message.includes?("/ghost.png")
            end.should be_true
          end
        end
      end

      it "does not validate external [pwa] precache URLs" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[pwa]\nenabled = true\nprecache_urls = ["https://cdn.example.com/app.js"]\n))

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? { |i| i.id == "config-path-missing" && i.message.includes?("precache") }.should be_false
          end
        end
      end

      it "strips query string and fragment before resolving referenced paths" do
        # `/images/og.png?v=2` should resolve to /images/og.png on disk.
        # Without stripping, doctor would emit a spurious config-path-missing.
        Dir.mktmpdir do |dir|
          static_dir = File.join(dir, "static")
          FileUtils.mkdir_p(File.join(static_dir, "images"))
          File.write(File.join(static_dir, "images", "og.png"), "fake png")

          config_path = File.join(dir, "config.toml")
          File.write(config_path, %(title = "T"\nbase_url = "http://x"\n[og]\ndefault_image = "/images/og.png?v=2"\n))

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: static_dir,
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? { |i| i.id == "config-path-missing" }.should be_false
          end
        end
      end

      it "warns for missing [auto_includes] dirs (when enabled)" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, <<-TOML)
            title = "T"
            base_url = "http://x"
            [auto_includes]
            enabled = true
            dirs = ["assets/css", "assets/js"]
            TOML

          static_dir = File.join(dir, "static")
          FileUtils.mkdir_p(File.join(static_dir, "assets", "css")) # only css exists

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: static_dir,
          )
          Dir.cd(dir) do
            issues = doctor.run
            missing = issues.select { |i| i.id == "config-dir-missing" && i.message.includes?("auto_includes") }
            missing.size.should eq(1)
            missing.first.message.should contain("assets/js")
          end
        end
      end

      it "does not check [auto_includes] when disabled" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, <<-TOML)
            title = "T"
            base_url = "http://x"
            [auto_includes]
            enabled = false
            dirs = ["does/not/exist"]
            TOML

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: File.join(dir, "static"),
          )
          Dir.cd(dir) do
            issues = doctor.run
            issues.any? { |i| i.id == "config-dir-missing" }.should be_false
          end
        end
      end

      it "warns for missing [[assets.bundles]] files relative to assets.source_dir" do
        Dir.mktmpdir do |dir|
          static_dir = File.join(dir, "static")
          FileUtils.mkdir_p(File.join(static_dir, "css"))
          File.write(File.join(static_dir, "css", "reset.css"), "")
          # css/style.css missing on purpose

          config_path = File.join(dir, "config.toml")
          File.write(config_path, <<-TOML)
            title = "T"
            base_url = "http://x"
            [assets]
            enabled = true
            source_dir = "static"
            [[assets.bundles]]
            name = "main.css"
            files = ["css/reset.css", "css/style.css"]
            TOML

          doctor = Hwaro::Services::Doctor.new(
            content_dir: File.join(dir, "content"),
            config_path: config_path,
            templates_dir: File.join(dir, "templates"),
            static_dir: static_dir,
          )
          Dir.cd(dir) do
            issues = doctor.run
            missing = issues.select { |i| i.id == "config-path-missing" && i.message.includes?("assets.bundles") }
            missing.size.should eq(1)
            missing.first.message.should contain("css/style.css")
          end
        end
      end

      # A site with no content directory builds zero pages, so doctor must
      # say so instead of reporting "no issues found". It still must not
      # emit per-file front-matter issues — there are no files to scan.
      it "reports the missing content directory instead of scanning it" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          # No content dir at all.
          doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          missing = issues.select { |i| i.id == "content-dir-missing" }
          missing.size.should eq(1)
          missing.first.level.should eq(:warning)
          issues.any? { |i| i.id == "content-frontmatter-invalid" || i.id == "content-read-error" }.should be_false
        end
      end

      it "also scans nested directories and .markdown extension" do
        Dir.mktmpdir do |dir|
          config_path = File.join(dir, "config.toml")
          File.write(config_path, base_config)
          content_dir = File.join(dir, "content")
          FileUtils.mkdir_p(File.join(content_dir, "posts", "deep"))
          File.write(File.join(content_dir, "posts", "deep", "bad.markdown"), "+++\ntitle = \"Broken\n+++\n")

          doctor = Hwaro::Services::Doctor.new(content_dir: content_dir, config_path: config_path, templates_dir: File.join(dir, "templates"))
          issues = doctor.run
          issues.any? do |i|
            i.category == "content" && (i.file || "").ends_with?("bad.markdown")
          end.should be_true
        end
      end

      # A page/section can register a menu name that no [[menus.*]] block
      # declares — but ONLY worth flagging when config declares at least one
      # menu at all, since a fully front-matter-defined menu (no [[menus.*]]
      # anywhere) is a legal, supported setup on its own.
      it "warns when front matter registers a menu name not declared in config" do
        issues = run_doctor(
          base_config(%(\n[[menus.main]]\nname = "Home"\nurl = "/"\n)),
          {"post.md" => %(+++\ntitle = "Post"\nmenus = ["sidebar"]\n+++\nBody\n)}
        )
        issues.any? { |i| i.id == "menu-undeclared" && i.message.includes?("sidebar") && i.message.includes?("main") }.should be_true
      end

      it "does not warn when front matter registers a menu name that config declares" do
        issues = run_doctor(
          base_config(%(\n[[menus.main]]\nname = "Home"\nurl = "/"\n)),
          {"post.md" => %(+++\ntitle = "Post"\nmenus = ["main"]\n+++\nBody\n)}
        )
        issues.any?(&.id.==("menu-undeclared")).should be_false
      end

      it "treats the [menus] auto_sections menu as declared" do
        issues = run_doctor(
          base_config(%(\n[menus]\nauto_sections = "main"\n\n[[menus.footer]]\nname = "Privacy"\nurl = "/privacy/"\n)),
          {"post.md" => %(+++\ntitle = "Post"\nmenus = ["main"]\n+++\nBody\n)}
        )
        issues.any?(&.id.==("menu-undeclared")).should be_false
      end

      it "accepts an auto_sections entry's directory as a config parent" do
        config = base_config(%(\n[menus]\nauto_sections = "main"\n\n[[menus.main]]\nname = "API"\nurl = "/docs/api/"\nparent = "docs"\n\n[[menus.main]]\nname = "Typo"\nurl = "/x/"\nparent = "dcos"\n))
        issues = run_doctor(config, {"docs/_index.md" => %(+++\ntitle = "Docs"\n+++\n)})
        parents = issues.select(&.id.==("menu-parent-undefined"))
        parents.map(&.message).join.should_not contain("\"API\"")
        parents.map(&.message).join.should contain("\"Typo\"")
      end

      it "does not warn about undeclared front-matter menus when config declares no menus at all" do
        issues = run_doctor(
          base_config,
          {"post.md" => %(+++\ntitle = "Post"\nmenus = ["main"]\n+++\nBody\n)}
        )
        issues.any?(&.id.==("menu-undeclared")).should be_false
      end
    end
  end

  describe "ConfigSnippets drift guard" do
    it "doctor_snippet_for returns non-nil for every SECTION_REGISTRY key" do
      Hwaro::Services::ConfigSnippets::SECTION_REGISTRY.each_key do |key|
        Hwaro::Services::ConfigSnippets.doctor_snippet_for(key).should_not be_nil,
          "ConfigSnippets.doctor_snippet_for(#{key.inspect}) returned nil — add a case branch"
      end
    end

    it "doctor_snippet_for returns non-nil for every SUB_SECTION_REGISTRY key" do
      Hwaro::Services::ConfigSnippets::SUB_SECTION_REGISTRY.each_key do |parent, child|
        key = "#{parent}.#{child}"
        Hwaro::Services::ConfigSnippets.doctor_snippet_for(key).should_not be_nil,
          "ConfigSnippets.doctor_snippet_for(#{key.inspect}) returned nil — add a case branch"
      end
    end
  end

  describe "Issue JSON serialization" do
    it "serializes level (Symbol) as a plain string in JSON" do
      issue = Hwaro::Services::Issue.new(
        id: "test-rule",
        level: :warning,
        category: "config",
        file: "config.toml",
        message: "something",
      )
      json = issue.to_json
      json.should contain(%("level":"warning"))
      json.should contain(%("id":"test-rule"))
      json.should contain(%("category":"config"))
    end

    it "omits file from JSON when nil" do
      issue = Hwaro::Services::Issue.new(
        id: "x",
        level: :error,
        category: "structure",
        file: nil,
        message: "m",
      )
      json = issue.to_json
      json.should_not contain(%("file":))
      json.should contain(%("level":"error"))
    end

    it "emits every level the doctor service can produce as its name" do
      [:error, :warning, :info].each do |level|
        issue = Hwaro::Services::Issue.new(id: "x", level: level, category: "config", file: nil, message: "m")
        JSON.parse(issue.to_json)["level"].should eq(level.to_s)
      end
    end
  end
end

describe "Hwaro::Services::CHECK_GROUPS" do
  # `CHECK_GROUPS` is the registry the CLI renders its inline ✓/⚠/✗ board
  # from. An id that never made it into the registry still prints in the
  # detail list below the board, but its check line renders a green ✓ — an
  # all-clear board over a warning. `menu-parent-undefined`,
  # `menu-undeclared` and `structure-missing-index` all drifted out of it
  # that way, so pin the invariant to the source rather than to a list a
  # future diagnostic can forget to join.
  it "declares every issue id the Doctor service emits" do
    # The service is split across doctor.cr and doctor/*.cr; scan them all.
    root = File.expand_path("../../../src/services", __DIR__)
    sources = [File.join(root, "doctor.cr")] + Dir.glob(File.join(root, "doctor", "*.cr")).sort!
    source = sources.join("\n") { |path| File.read(path) }
    emitted = source.scan(/id: "([a-z0-9-]+)"/).map { |m| m[1] }.uniq!
    emitted.empty?.should be_false

    unregistered = emitted.reject { |id| Hwaro::Services::Doctor.known_issue_id?(id) }
    unregistered.should eq([] of String)
  end

  it "recognizes the generated missing-config-* ids as ignorable" do
    Hwaro::Services::Doctor.known_issue_id?("missing-config-pwa").should be_true
    Hwaro::Services::Doctor.known_issue_id?("missing-config-content.files").should be_true
    Hwaro::Services::Doctor.known_issue_id?("missing-config-sitempa").should be_false
    Hwaro::Services::Doctor.known_issue_id?("template-unclosed-block").should be_false
  end

  it "lists the blocking id inside the group it blocks" do
    Hwaro::Services::CHECK_GROUPS.each do |group|
      group.blocked_by.each do |id|
        group.checks.any?(&.issue_ids.includes?(id)).should be_true
      end
    end
  end
end

describe "Hwaro::Services::Doctor multilingual page bundles" do
  private_multilingual_config = <<-TOML
    title = "My Site"
    base_url = "https://example.com"
    default_language = "en"

    [languages.en]
    name = "English"

    [languages.ko]
    name = "Korean"
    TOML

  # Reproduced on hwaro's own docs site: `content/deploy/docker/` holds
  # `index.md` + `index.ko.md` — an ordinary multilingual page bundle — and
  # doctor reported "Section directory missing _index.md" for every one of
  # them because only the bare `index.md` spelling counted as a bundle index.
  # Mirrors hwaro's own docs tree: a section with `_index.md` holding page
  # bundles, each of which is `index.md` + `index.ko.md`.
  private_bundle_site = ->(dir : String) do
    File.write(File.join(dir, "config.toml"), private_multilingual_config)
    section = File.join(dir, "content", "deploy")
    bundle = File.join(section, "docker")
    FileUtils.mkdir_p(bundle)
    File.write(File.join(section, "_index.md"), "+++\ntitle = \"Deploy\"\n+++\nbody\n")
    File.write(File.join(bundle, "index.md"), "+++\ntitle = \"Docker\"\n+++\nbody\n")
    bundle
  end

  it "does not flag a page bundle whose only extra file is a translation" do
    Dir.mktmpdir do |dir|
      bundle = private_bundle_site.call(dir)
      File.write(File.join(bundle, "index.ko.md"), "+++\ntitle = \"도커\"\n+++\nbody\n")

      doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: File.join(dir, "config.toml"))
      doctor.run.any? { |i| i.id == "structure-missing-index" }.should be_false
    end
  end

  # The undeclared-suffix case must keep behaving like a loose page: a
  # bundle holding `index.md` + `notes.md` is still a section candidate.
  it "still flags a bundle whose extra markdown is not a translation" do
    Dir.mktmpdir do |dir|
      bundle = private_bundle_site.call(dir)
      File.write(File.join(bundle, "notes.md"), "+++\ntitle = \"N\"\n+++\nbody\n")

      doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: File.join(dir, "config.toml"))
      doctor.run.any? { |i| i.id == "structure-missing-index" }.should be_true
    end
  end

  it "accepts a per-language _index as the section index" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, private_multilingual_config)
      section = File.join(dir, "content", "guides")
      FileUtils.mkdir_p(section)
      File.write(File.join(section, "_index.ko.md"), "+++\ntitle = \"안내\"\n+++\nbody\n")
      File.write(File.join(section, "a.md"), "+++\ntitle = \"A\"\n+++\nbody\n")

      doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
      doctor.run.any? { |i| i.id == "structure-missing-index" }.should be_false
    end
  end
end

describe "Hwaro::Services::Doctor referenced paths with their own origin" do
  # `[og] default_image` explicitly supports absolute URLs
  # (`OgConfig#resolve_image_url` returns them untouched), so resolving
  # them against `static/` reported every CDN-hosted OG image as a missing
  # file.
  it "does not report a remote [og] default_image as a missing file" do
    ["https://cdn.example.com/og.png", "//cdn.example.com/og.png", "data:image/png;base64,AAAA"].each do |value|
      issues = run_doctor(%(title = "My Site"\nbase_url = "https://example.com"\n\n[og]\ndefault_image = "#{value}"\n))
      issues.any? { |i| i.id == "config-path-missing" }.should be_false
    end
  end

  it "still reports a project-relative [og] default_image that does not exist" do
    issues = run_doctor(%(title = "My Site"\nbase_url = "https://example.com"\n\n[og]\ndefault_image = "/images/nope.png"\n))
    issues.any? { |i| i.id == "config-path-missing" }.should be_true
  end
end

describe "Hwaro::Services::Doctor#fix_config through a symlink" do
  # `File.rename` replaces the path it targets. Aimed at the link itself it
  # dropped a regular file on top of `config.toml -> shared/config.toml`,
  # reported the fix as applied, and left the file the site actually builds
  # from unchanged.
  it "writes through the symlink instead of replacing it" do
    Dir.mktmpdir do |dir|
      real_dir = File.join(dir, "shared")
      FileUtils.mkdir_p(real_dir)
      real_path = File.join(real_dir, "config.toml")
      File.write(real_path, %(title = "My Site"\nbase_url = "https://example.com/"\n))
      link_path = File.join(dir, "config.toml")
      File.symlink(File.join("shared", "config.toml"), link_path)

      doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: link_path)
      summary = doctor.fix_config(approve_sections: false)

      summary.value_fixes.map(&.field).should contain("base_url")
      File.symlink?(link_path).should be_true
      File.read(real_path).should contain(%(base_url = "https://example.com"))
      File.read(real_path).should_not contain(%(base_url = "https://example.com/"))
    end
  end
end

describe "Hwaro::Services::Doctor skip state vs [doctor] ignore" do
  # Review finding: the CLI used to compute "did this group's scan run?"
  # from the post-ignore issue list. `content-dir-missing` is a warning and
  # therefore ignorable, so `ignore = ["content-dir-missing"]` hid it AND
  # took the group's skip state with it — every check under `content/` went
  # back to rendering ✓ for a site with no content directory. Silencing a
  # report is not the same as the scan having run.
  it "records a blocking id even when [doctor] ignore hides it" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n\n[doctor]\nignore = ["content-dir-missing"]\n))

      doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
      issues = doctor.run

      issues.any? { |i| i.id == "content-dir-missing" }.should be_false
      doctor.observed_blocking_ids.includes?("content-dir-missing").should be_true
    end
  end

  it "leaves the observed set empty on a site with nothing blocked" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))
      FileUtils.mkdir_p(File.join(dir, "content"))
      templates = File.join(dir, "templates")
      FileUtils.mkdir_p(templates)
      File.write(File.join(templates, "page.html"), "x")
      File.write(File.join(templates, "section.html"), "x")

      doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path, templates_dir: templates)
      doctor.run
      doctor.observed_blocking_ids.empty?.should be_true
    end
  end
end

describe "Hwaro::Services::Doctor without a usable config" do
  # Review finding: the section-index walk derives its per-language index
  # spellings from the config, so with an unparseable one every
  # `index.md` + `index.ko.md` bundle was reported as a broken section —
  # the false positive this PR fixes, reappearing on a broken config.
  it "does not run the section-index walk it cannot run correctly" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, "title = \"x\"\nthis is not toml\n")
      bundle = File.join(dir, "content", "deploy", "docker")
      FileUtils.mkdir_p(bundle)
      File.write(File.join(bundle, "index.md"), "+++\ntitle = \"D\"\n+++\nbody\n")
      File.write(File.join(bundle, "index.ko.md"), "+++\ntitle = \"디\"\n+++\nbody\n")

      doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path)
      issues = doctor.run

      issues.any? { |i| i.id == "config-parse-error" }.should be_true
      issues.any? { |i| i.id == "structure-missing-index" }.should be_false
    end
  end

  # The checks that need a config declare it, so the board renders them as
  # skipped instead of as passing.
  it "declares the config dependency on the checks that have one" do
    content = Hwaro::Services::CHECK_GROUPS.find! { |g| g.key == :content }
    %w[menu-undeclared structure-missing-index].each do |id|
      spec = content.checks.find!(&.issue_ids.includes?(id))
      spec.blocked_by.should eq(Hwaro::Services::CONFIG_BLOCKING_IDS)
    end
    # The front-matter parse check runs without a config and must NOT be skipped.
    parse_check = content.checks.find!(&.issue_ids.includes?("content-frontmatter-invalid"))
    parse_check.blocked_by.should be_empty
  end
end

describe "Hwaro::Services::Doctor title advisory" do
  # Review finding: an ABSENT title reaches the check as the internal
  # "Hwaro Site" fallback, so reporting it as a placeholder *value* sent
  # the user grepping for a string their config doesn't contain.
  it "distinguishes an unset title from a placeholder one" do
    unset = run_doctor(%(base_url = "https://example.com"\n)).find! { |i| i.id == "title-default" }
    unset.message.should contain("not set")
    unset.message.should_not contain("still the placeholder")

    placeholder = run_doctor(%(title = "My Hwaro Site"\nbase_url = "https://example.com"\n)).find! { |i| i.id == "title-default" }
    placeholder.message.should contain("still the placeholder")
  end
end

describe "Hwaro::Services::Doctor#fix_config temp files" do
  # Review finding: the pid in the temp name is what keeps two concurrent
  # runs from renaming each other's half-written file into place, but with
  # a unique name per run a SIGKILL'd run's file would never be cleaned up
  # by anything. Sweep the ones whose owning process is gone; leave a live
  # run's file alone.
  it "sweeps a dead run's temp file and spares a live one" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com/"\n))
      dead = "#{config_path}.999999.hwaro-tmp"
      # A DIFFERENT live process — our own pid is the path fix_config
      # writes to and renames away, so it can't stand in for one.
      live = "#{config_path}.#{Process.ppid}.hwaro-tmp"
      File.write(dead, "abandoned")
      File.write(live, "in flight")

      Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path).fix_config

      File.exists?(dead).should be_false
      File.exists?(live).should be_true
      File.read(config_path).should contain(%(base_url = "https://example.com"))
    end
  end
end

describe "sass diagnostics" do
  it "warns when SCSS files sit in a Zola-style root sass/ directory" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))
      FileUtils.mkdir_p(File.join(dir, "sass"))
      File.write(File.join(dir, "sass", "style.scss"), ".a { color: red; }")

      issues = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path).run
      issue = issues.find { |i| i.id == "sass-dir-not-scanned" }
      issue.should_not be_nil
      issue.not_nil!.level.should eq(:warning)
    end
  end

  # features/sass "Bundles": `[[assets.bundles]]` may name `.scss` files, and
  # the build compiles them from `[assets] source_dir` — sass/ included.
  it "does not warn when an asset bundle compiles its SCSS from sass/" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n[sass]\nenabled = true\n[assets]\nenabled = true\nsource_dir = "sass"\n[[assets.bundles]]\nname = "main.css"\nfiles = ["main.scss"]\n))
      FileUtils.mkdir_p(File.join(dir, "sass"))
      File.write(File.join(dir, "sass", "main.scss"), ".a { color: red; }")

      issues = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path).run
      issues.any? { |i| i.id == "sass-dir-not-scanned" }.should be_false
    end
  end

  it "does not warn for an empty or SCSS-less sass/ directory" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))
      FileUtils.mkdir_p(File.join(dir, "sass"))
      File.write(File.join(dir, "sass", "notes.txt"), "not scss")

      issues = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: config_path).run
      issues.any? { |i| i.id == "sass-dir-not-scanned" }.should be_false
    end
  end

  it "advises when static/ holds SCSS entries but [sass] is disabled" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))
      static_dir = File.join(dir, "static", "css")
      FileUtils.mkdir_p(static_dir)
      File.write(File.join(static_dir, "style.scss"), ".a { color: red; }")
      File.write(File.join(static_dir, "_partial.scss"), "$c: red;")

      issues = Hwaro::Services::Doctor.new(
        content_dir: File.join(dir, "content"),
        config_path: config_path,
        static_dir: File.join(dir, "static"),
      ).run
      issue = issues.find { |i| i.id == "sass-disabled-with-sources" }
      issue.should_not be_nil
      issue.not_nil!.level.should eq(:info)
      issue.not_nil!.message.should contain("1 SCSS entry file(s)")
    end
  end

  # `[static] exclude` keeps the sources out of the output entirely, so the
  # "they publish as raw .scss" advisory would be false.
  it "does not count SCSS entries that [static] exclude keeps out of the output" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n\n[static]\nexclude = ["vendor/**"]\n))
      FileUtils.mkdir_p(File.join(dir, "static", "css"))
      FileUtils.mkdir_p(File.join(dir, "static", "vendor"))
      File.write(File.join(dir, "static", "vendor", "lib.scss"), ".a { color: red; }")

      doctor = Hwaro::Services::Doctor.new(
        content_dir: File.join(dir, "content"),
        config_path: config_path,
        static_dir: File.join(dir, "static"),
      )
      doctor.run.any? { |i| i.id == "sass-disabled-with-sources" }.should be_false

      File.write(File.join(dir, "static", "css", "style.scss"), ".a { color: red; }")
      issue = doctor.run.find! { |i| i.id == "sass-disabled-with-sources" }
      issue.message.should contain("1 SCSS entry file(s)")
    end
  end

  it "stays quiet when [sass] is enabled for static/ SCSS entries" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n\n[sass]\nenabled = true\n))
      static_dir = File.join(dir, "static", "css")
      FileUtils.mkdir_p(static_dir)
      File.write(File.join(static_dir, "style.scss"), ".a { color: red; }")

      issues = Hwaro::Services::Doctor.new(
        content_dir: File.join(dir, "content"),
        config_path: config_path,
        static_dir: File.join(dir, "static"),
      ).run
      issues.any? { |i| i.id == "sass-disabled-with-sources" }.should be_false
    end
  end

  it "stays quiet when only partials sit under static/ with [sass] disabled" do
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "config.toml")
      File.write(config_path, %(title = "My Site"\nbase_url = "https://example.com"\n))
      static_dir = File.join(dir, "static", "css")
      FileUtils.mkdir_p(static_dir)
      File.write(File.join(static_dir, "_partial.scss"), "$c: red;")

      issues = Hwaro::Services::Doctor.new(
        content_dir: File.join(dir, "content"),
        config_path: config_path,
        static_dir: File.join(dir, "static"),
      ).run
      issues.any? { |i| i.id == "sass-disabled-with-sources" }.should be_false
    end
  end
end

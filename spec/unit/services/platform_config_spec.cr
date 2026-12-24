require "../../spec_helper"
require "../../../src/services/platform_config"

describe Hwaro::Services::PlatformConfig do
  describe "#output_filename" do
    it "returns netlify.toml for netlify" do
      config = Hwaro::Models::Config.new
      generator = Hwaro::Services::PlatformConfig.new(config)
      generator.output_filename("netlify").should eq("netlify.toml")
    end

    it "returns vercel.json for vercel" do
      config = Hwaro::Models::Config.new
      generator = Hwaro::Services::PlatformConfig.new(config)
      generator.output_filename("vercel").should eq("vercel.json")
    end

    it "returns wrangler.toml for cloudflare" do
      config = Hwaro::Models::Config.new
      generator = Hwaro::Services::PlatformConfig.new(config)
      generator.output_filename("cloudflare").should eq("wrangler.toml")
    end

    it "returns .forgejo workflow path for codeberg-pages" do
      config = Hwaro::Models::Config.new
      generator = Hwaro::Services::PlatformConfig.new(config)
      generator.output_filename("codeberg-pages").should eq(".forgejo/workflows/deploy.yml")
    end
  end

  describe "#generate" do
    describe "netlify" do
      it "generates valid netlify.toml with build settings" do
        config = Hwaro::Models::Config.new
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("netlify")

        result.should contain("[build]")
        result.should contain("command = \"hwaro build\"")
        result.should contain("publish = \"public\"")
        result.should contain("[build.environment]")
      end

      it "includes cache headers for fingerprinted pipeline assets" do
        config = Hwaro::Models::Config.new
        config.assets.enabled = true
        config.assets.bundles << Hwaro::Models::AssetBundleConfig.new("main.css", ["css/main.css"])
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("netlify")

        result.should contain("[[headers]]")
        result.should contain("Cache-Control")
      end

      # Regression: `/assets/*` was marked `immutable` for a year even when
      # nothing there is content-hashed (asset pipeline off — the default —
      # or fingerprint = false), so browsers kept stale CSS/JS after deploys.
      it "omits the immutable cache rule when assets are not fingerprinted" do
        config = Hwaro::Models::Config.new
        Hwaro::Services::PlatformConfig.new(config).generate("netlify").should_not contain("immutable")

        config = Hwaro::Models::Config.new
        config.assets.enabled = true
        config.assets.fingerprint = false
        Hwaro::Services::PlatformConfig.new(config).generate("netlify").should_not contain("[[headers]]")
      end

      # Regression: `fingerprint` defaults to true but only bundle outputs are
      # hashed — with no bundles, or with `static/assets/` copied verbatim
      # into the same URL space, unhashed files were still marked immutable.
      it "omits the immutable cache rule when unhashed files share the asset dir" do
        config = Hwaro::Models::Config.new
        config.assets.enabled = true
        Hwaro::Services::PlatformConfig.new(config).generate("netlify").should_not contain("immutable")

        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            config.assets.bundles << Hwaro::Models::AssetBundleConfig.new("main.css", ["css/main.css"])
            Hwaro::Services::PlatformConfig.new(config).generate("netlify").should contain("immutable")

            FileUtils.mkdir_p("static/assets/css")
            Hwaro::Services::PlatformConfig.new(config).generate("netlify").should_not contain("immutable")
            JSON.parse(Hwaro::Services::PlatformConfig.new(config).generate("vercel"))["headers"]?.should be_nil
          end
        end
      end

      # Regression for gh#528 (D): the example HWARO_VERSION pin had
      # hardcoded "0.5.0" and went stale across releases. Use the
      # current `Hwaro::VERSION` so users copy-pasting the comment
      # never see an out-of-date number.
      it "pins the example HWARO_VERSION to the current build" do
        config = Hwaro::Models::Config.new
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("netlify")

        result.should contain("# HWARO_VERSION = \"#{Hwaro::VERSION}\"")
        result.should_not contain("# HWARO_VERSION = \"0.5.0\"")
      end
    end

    describe "vercel" do
      it "generates valid JSON with build settings" do
        config = Hwaro::Models::Config.new
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("vercel")

        parsed = JSON.parse(result)
        parsed["buildCommand"].as_s.should eq("hwaro build")
        parsed["outputDirectory"].as_s.should eq("public")
      end

      it "includes cache headers for fingerprinted pipeline assets" do
        config = Hwaro::Models::Config.new
        config.assets.enabled = true
        config.assets.bundles << Hwaro::Models::AssetBundleConfig.new("main.css", ["css/main.css"])
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("vercel")

        parsed = JSON.parse(result)
        parsed["headers"].as_a.should_not be_empty
      end

      it "omits the immutable cache rule when assets are not fingerprinted" do
        config = Hwaro::Models::Config.new
        parsed = JSON.parse(Hwaro::Services::PlatformConfig.new(config).generate("vercel"))
        parsed["headers"]?.should be_nil
        parsed["outputDirectory"].as_s.should eq("public")
      end
    end

    describe "cloudflare" do
      it "generates a Cloudflare Pages Wrangler output directory" do
        config = Hwaro::Models::Config.new
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("cloudflare")

        result.should contain("pages_build_output_dir = \"./public\"")
        result.should_not contain("[site]")
        result.should contain("compatibility_date")
      end

      it "derives project name from site title" do
        config = Hwaro::Models::Config.new
        config.title = "My Cool Blog"
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("cloudflare")

        result.should contain("name = \"my-cool-blog\"")
      end

      # A symbol-only or empty title sanitizes to an empty string; without the
      # fallback wrangler emits `name = ""` which Cloudflare rejects.
      it "falls back to 'my-site' when the title sanitizes to empty" do
        config = Hwaro::Models::Config.new
        config.title = "!!!"
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("cloudflare")

        result.should contain("name = \"my-site\"")
        result.should_not contain("name = \"\"")
      end

      it "collapses symbol runs and strips leading/trailing dashes from the project name" do
        config = Hwaro::Models::Config.new
        config.title = "--Hi  There!!--"
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("cloudflare")

        result.should contain("name = \"hi-there\"")
      end

      # Cloudflare Pages reads `_redirects` from the build output, and every
      # build regenerates that tree, so a hand-written `public/_redirects` is
      # lost on the next build. The file belongs in static/, which the build
      # copies into the output.
      it "tells users to put _redirects in static/, not the build output" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/p.md", "---\ntitle: P\naliases:\n  - /old/\n---\nBody\n")

            result = Hwaro::Services::PlatformConfig.new(Hwaro::Models::Config.new).generate("cloudflare")

            result.should contain("`static/_redirects`")
            result.should_not contain("public/_redirects")
          end
        end
      end

      # _redirects is space-delimited; an alias with whitespace or a quote would
      # split into the wrong number of fields and corrupt the file, so such
      # entries are skipped while well-formed ones are kept.
      it "skips redirect aliases containing whitespace or quotes" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/p.md", "---\ntitle: P\naliases:\n  - /old url/\n  - \"/qu\\\"ote/\"\n  - /clean/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("cloudflare")

            # Clean alias is emitted as a `# from to 301` comment line.
            result.should contain("# /clean/ /posts/p/ 301")
            result.should_not contain("/old url/")
            result.should_not contain("/qu\"ote/")
          end
        end
      end

      # The note ends up in wrangler.toml as a `#` comment; a control
      # character (NUL, ESC, DEL) is invalid there and made the file unparseable.
      it "skips redirect aliases containing control characters" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/p.md", "---\ntitle: P\naliases:\n  - \"/a\\0b/\"\n  - \"/c\\x1bd/\"\n  - /clean/\n---\nContent here\n")

            result = Hwaro::Services::PlatformConfig.new(Hwaro::Models::Config.new).generate("cloudflare")

            result.should contain("# /clean/ /posts/p/ 301")
            result.chars.none? { |char| char.ascii_control? && char != '\n' }.should be_true
          end
        end
      end
    end

    describe "aliases" do
      # `/*` is a literal path to the build, a rule for every page to a host.
      it "leaves out aliases the host would read as a pattern" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content")
            File.write("content/p.md", "---\ntitle: P\naliases:\n  - \"/*\"\n  - \"/:any\"\n  - \"/(.*)\"\n  - /clean/\n---\nBody\n")
            generate = ->(platform : String) { Hwaro::Services::PlatformConfig.new(Hwaro::Models::Config.new).generate(platform) }
            netlify = ""
            log = with_captured_log { netlify = generate.call("netlify") }
            netlify.should contain(%(from = "/clean/"))
            netlify.should_not match(/from = "[^"]*[*:]/)
            log.should contain("/:any")
            JSON.parse(generate.call("vercel"))["redirects"].as_a.map(&.["source"].as_s).should eq(["/clean/"])
            generate.call("cloudflare").scan(/^# (\/\S*) \S+ 301$/m).map(&.[1]).should_not contain("/*/")
          end
        end
      end

      it "includes redirects from YAML frontmatter aliases" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/new-post.md", "---\ntitle: New Post\naliases:\n  - /old-url/\n  - /another-old-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("[[redirects]]")
            result.should contain("from = \"/old-url/\"")
            result.should contain("from = \"/another-old-url/\"")
            result.should contain("to = \"/posts/new-post/\"")
            result.should contain("status = 301")
            result.should contain("force = true")
          end
        end
      end

      it "skips draft aliases" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/draft-post.md", "---\ntitle: Draft Post\ndraft: true\naliases:\n  - /old-draft-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should_not contain("/old-draft-url/")
          end
        end
      end

      it "calculates multilingual aliases correctly" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/hello.ko.md", "---\ntitle: Hello KO\naliases:\n  - /old-ko-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("from = \"/old-ko-url/\"")
            result.should contain("to = \"/ko/posts/hello/\"")
          end
        end
      end

      it "routes aliases for declared hyphenated language codes (zh-tw)" do
        # Mirror of the build's declared-code suffix matching: a declared
        # `zh-tw` produces `/zh-tw/…` URLs, so the redirect target must too.
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/hello.zh-tw.md", "---\ntitle: Hello TW\naliases:\n  - /old-tw-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.languages["zh-tw"] = Hwaro::Models::LanguageConfig.new("zh-tw")
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("from = \"/old-tw-url/\"")
            result.should contain("to = \"/zh-tw/posts/hello/\"")
          end
        end
      end

      it "includes redirects in vercel JSON format" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/new-post.md", "---\ntitle: New Post\naliases:\n  - /old-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("vercel")

            parsed = JSON.parse(result)
            parsed["redirects"].as_a.size.should eq(1)
            parsed["redirects"][0]["source"].as_s.should eq("/old-url/")
            parsed["redirects"][0]["destination"].as_s.should eq("/posts/new-post/")
            parsed["redirects"][0]["statusCode"].as_i.should eq(301)
          end
        end
      end

      it "includes redirects from TOML frontmatter" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/new-post.md", "+++\ntitle = \"New Post\"\naliases = [\"/old-url/\", \"/another/\"]\n+++\nContent here\n")

            config = Hwaro::Models::Config.new
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("from = \"/old-url/\"")
            result.should contain("from = \"/another/\"")
          end
        end
      end

      it "uses slug for redirect target URL when specified" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/old-title.md", "---\ntitle: Better Title\nslug: better-title\naliases:\n  - /old-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("to = \"/posts/better-title/\"")
            result.should_not contain("to = \"/posts/old-title/\"")
          end
        end
      end

      it "uses custom_path for redirect target URL when specified" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/my-post.md", "---\ntitle: My Post\npath: custom/location\naliases:\n  - /old-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("to = \"/custom/location/\"")
          end
        end
      end

      it "applies permalink mapping for redirect target URL" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/my-post.md", "---\ntitle: My Post\naliases:\n  - /old-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.permalinks["posts"] = "blog"
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("to = \"/blog/my-post/\"")
            result.should_not contain("to = \"/posts/my-post/\"")
          end
        end
      end

      # Regression: on a subpath deploy (base_url with a path component) the
      # build writes redirect HTML pointing at `/myrepo/...`, so the platform
      # config's alias redirects and asset cache rule must carry base_path too,
      # otherwise they diverge from the build and point at the domain root.
      it "carries base_path into redirect from/to and the cache header on subpath deploys" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content")
            File.write("content/moved.md", "---\ntitle: Moved\naliases:\n  - /old/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.base_url = "https://example.com/myrepo/"
            config.assets.enabled = true
            config.assets.bundles << Hwaro::Models::AssetBundleConfig.new("main.css", ["css/main.css"])
            generator = Hwaro::Services::PlatformConfig.new(config)

            netlify = generator.generate("netlify")
            netlify.should contain("from = \"/myrepo/old/\"")
            netlify.should contain("to = \"/myrepo/moved/\"")
            netlify.should contain("for = \"/myrepo/assets/*\"")

            vercel = JSON.parse(generator.generate("vercel"))
            vercel["redirects"][0]["source"].as_s.should eq("/myrepo/old/")
            vercel["redirects"][0]["destination"].as_s.should eq("/myrepo/moved/")
            vercel["headers"][0]["source"].as_s.should eq("/myrepo/assets/(.*)")
          end
        end
      end

      # An alias is arbitrary user frontmatter; a quote must be TOML-escaped
      # or the emitted netlify.toml is unparseable, breaking the user's
      # deploy. A backslash alias is refused by the build (no redirect stub),
      # so it is skipped here too; the backslash escape is exercised through
      # `[build] output_dir` instead.
      it "escapes TOML-special characters in netlify redirect from/to so the block stays parseable" do
        posix_only!("`\\` in output_dir is a path separator on Windows")
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            # YAML double-quoted scalars inject a literal quote and backslash
            # into the alias values.
            File.write("content/posts/p.md", "---\ntitle: P\naliases:\n  - \"/we\\\"ird/\"\n  - \"/back\\\\slash/\"\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.build.output_dir = "pub\\lic"
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = ""
            with_captured_log { result = generator.generate("netlify") }

            # The quote is escaped as \" and the backslash as \\.
            result.should contain("from = \"/we\\\"ird/\"")
            result.should contain("publish = \"pub\\\\lic\"")
            result.should_not contain("slash")

            # The emitted netlify.toml must parse as valid TOML, and the
            # escaped values must round-trip back to the original values.
            parsed = TOML.parse(result)
            froms = parsed["redirects"].as_a.map(&.["from"].as_s)
            froms.should eq(["/we\"ird/"])
            parsed["build"]["publish"].as_s.should eq("pub\\lic")
          end
        end
      end

      # Parity proof: the redirect target must flow through the same
      # PermalinkResolver token expansion as the build pipeline, otherwise
      # generated platform redirects point at URLs that do not exist.
      it "applies a token-pattern permalink for the redirect target URL" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts")
            File.write("content/posts/my-post.md", "---\ntitle: My Post\ndate: 2026-03-05\naliases:\n  - /old-url/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.permalinks["posts"] = ":year/:month/:day/:slug"
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("to = \"/2026/03/05/my-post/\"")
            result.should_not contain("to = \"/posts/my-post/\"")
          end
        end
      end

      it "expands :title and :section tokens in the redirect target URL" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/posts/tech")
            File.write("content/posts/tech/entry.md", "---\ntitle: Hello World\naliases:\n  - /old-entry/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.permalinks["posts"] = ":section/:title"
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("to = \"/posts/tech/hello-world/\"")
          end
        end
      end

      it "maps a nested alias to root for an empty-target permalink without doubling slashes" do
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("content/pages/contact")
            File.write("content/pages/contact/form.md", "---\ntitle: Contact\naliases:\n  - /old-contact/\n---\nContent here\n")

            config = Hwaro::Models::Config.new
            config.permalinks["pages"] = ""
            generator = Hwaro::Services::PlatformConfig.new(config)
            result = generator.generate("netlify")

            result.should contain("to = \"/contact/form/\"")
            result.should_not contain("to = \"//contact/form/\"")
          end
        end
      end
    end

    describe "github-pages" do
      it "builds with read permissions and deploys the artifact from the default branch" do
        result = Hwaro::Services::PlatformConfig.new(Hwaro::Models::Config.new).generate("github-pages")
        workflow = YAML.parse(result)
        jobs = workflow["jobs"]

        workflow["permissions"]["contents"].as_s.should eq("read")
        jobs["build"]["if"].as_s.should contain("github.event.repository.default_branch")
        jobs["build"]["steps"][1]["uses"].as_s.should eq("hahwul/hwaro@v#{Hwaro.release_channel}")
        jobs["build"]["steps"][1]["with"]["build_only"].as_bool.should be_true
        jobs["build"]["steps"][2]["if"].as_s.should eq("github.event_name != 'pull_request'")
        jobs["build"]["steps"][2]["uses"].as_s.should eq("actions/upload-pages-artifact@v5")
        jobs["build"]["steps"][2]["with"]["include-hidden-files"].as_bool.should be_true
        jobs["deploy"]["needs"].as_s.should eq("build")
        jobs["deploy"]["permissions"]["id-token"].as_s.should eq("write")
        jobs["deploy"]["steps"][0]["uses"].as_s.should eq("actions/deploy-pages@v5")
      end
    end

    describe "gitlab-ci" do
      it "generates a valid GitLab CI configuration with entrypoint override and correct default branch rule" do
        config = Hwaro::Models::Config.new
        generator = Hwaro::Services::PlatformConfig.new(config)
        result = generator.generate("gitlab-ci")

        result.should contain("image:")
        result.should contain("name: ghcr.io/hahwul/hwaro:#{Hwaro.release_channel}")
        result.should contain("entrypoint: [\"\"]")
        result.should contain("rules:")
        result.should contain("- if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH")
      end
    end

    describe "codeberg-pages" do
      it "publishes with the official git-pages action and workflow token" do
        result = Hwaro::Services::PlatformConfig.new(Hwaro::Models::Config.new).generate("codeberg-pages")
        deploy = YAML.parse(result)["jobs"]["deploy"]
        deploy["if"].as_s.should contain("forge.event.repository.default_branch")
        deploy["runs-on"].as_s.should eq("docker")
        deploy["container"]["image"].as_s.should eq("node:22-bookworm")
        deploy["steps"][1]["uses"].as_s.should eq("docker://ghcr.io/hahwul/hwaro:#{Hwaro.release_channel}")
        step = deploy["steps"][2]
        step["uses"].as_s.should eq("https://codeberg.org/git-pages/action@v2")
        step["with"]["site"].as_s.should contain("forge.event.repository.name == 'pages'")
        step["with"]["token"].as_s.should eq("${{ forge.token }}")
        result.should_not contain("git push")
      end
    end

    it "raises for unsupported platform" do
      config = Hwaro::Models::Config.new
      generator = Hwaro::Services::PlatformConfig.new(config)
      expect_raises(Exception, /Unsupported platform/) do
        generator.generate("firebase")
      end
    end
  end
end

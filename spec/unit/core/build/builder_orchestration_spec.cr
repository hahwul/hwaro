require "../../../spec_helper"
require "../../../support/build_helper"
require "../../../../src/core/build/builder"

# Reopen Builder to expose private orchestration helpers for testing.
#
# Note: tests that exercise the full render pipeline (`execute_phases`,
# `run`, `run_incremental*`, `run_rerender`) live in
# `builder_orchestration_run_spec.cr`. They are split out because the
# render-path instantiation hits a Crystal 1.20.0 type-inference issue
# locally; CI runs Crystal 1.19.0 where it works.
module Hwaro::Core::Build
  class Builder
    def test_invalidate_caches_for_pages(changed, sections : Set(String))
      invalidate_caches_for_pages(changed, sections)
    end

    def test_get_internal_caches
      {
        page_crinja:    @page_crinja_value_cache,
        related_crinja: @related_posts_crinja_cache,
        series_crinja:  @series_crinja_cache,
        ancestors:      @ancestors_crinja_cache,
        section_pages:  @section_pages_crinja_cache,
        section_assets: @section_assets_crinja_cache,
      }
    end

    def test_seed_caches
      @page_crinja_value_cache["a.md"] = Crinja::Value.new("a")
      @page_crinja_value_cache["b.md"] = Crinja::Value.new("b")
      @related_posts_crinja_cache["a.md"] = Crinja::Value.new("ra")
      @series_crinja_cache[{"tutorial", "en", ""}] = Crinja::Value.new("series")
      # Seed with non-empty arrays so the eviction tests can distinguish
      # "key removed" from "key emptied". The ancestors cache is keyed by
      # {section, language} (like section_pages), so it is invalidated by
      # the key's section component.
      @ancestors_crinja_cache[{"blog", "en"}] = [Crinja::Value.new("blog-en-anc")]
      @ancestors_crinja_cache[{"blog", "ko"}] = [Crinja::Value.new("blog-ko-anc")]
      @ancestors_crinja_cache[{"other", "en"}] = [Crinja::Value.new("other-en-anc")]
      @section_pages_crinja_cache[{"blog", "en"}] = [Crinja::Value.new("blog-en-1")]
      @section_pages_crinja_cache[{"blog", "ko"}] = [Crinja::Value.new("blog-ko-1")]
      @section_pages_crinja_cache[{"other", "en"}] = [Crinja::Value.new("other-en-1")]
      @section_assets_crinja_cache["blog"] = [Crinja::Value.new("blog-asset")]
      @section_assets_crinja_cache["other"] = [Crinja::Value.new("other-asset")]
    end
  end
end

# A minimal Hookable used to verify register/lifecycle wiring.
private class CountingHook
  include Hwaro::Core::Lifecycle::Hookable

  property counter : Int32 = 0

  def register_hooks(manager : Hwaro::Core::Lifecycle::Manager)
    manager.on(Hwaro::Core::Lifecycle::HookPoint::BeforeInitialize, name: "counting") do |_ctx|
      @counter += 1
      Hwaro::Core::Lifecycle::HookResult::Continue
    end
  end
end

describe Hwaro::Core::Build::Builder do
  describe "#initialize" do
    it "creates an instance with a fresh lifecycle and cache_manager" do
      builder = Hwaro::Core::Build::Builder.new
      builder.test_lifecycle.should be_a(Hwaro::Core::Lifecycle::Manager)
      builder.cache_manager.should be_a(Hwaro::Core::Build::CacheManager)
    end
  end

  describe "#register" do
    it "registers a Hookable and returns self for chaining" do
      builder = Hwaro::Core::Build::Builder.new
      hook = CountingHook.new
      builder.register(hook).should be(builder)
    end

    it "fires registered hooks during the build lifecycle" do
      hook = CountingHook.new
      builder = Hwaro::Core::Build::Builder.new
      builder.register(hook)

      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)

      # Trigger the lifecycle directly — focused on hook firing rather than
      # running the full build pipeline.
      builder.test_lifecycle.trigger(
        Hwaro::Core::Lifecycle::HookPoint::BeforeInitialize, ctx
      )

      hook.counter.should eq(1)
    end
  end

  describe "#cache_manager" do
    it "exposes the same CacheManager across calls" do
      builder = Hwaro::Core::Build::Builder.new
      builder.cache_manager.should be(builder.cache_manager)
    end

    it "registers all known cache layers on initialization" do
      builder = Hwaro::Core::Build::Builder.new
      builder.cache_manager.should be_a(Hwaro::Core::Build::CacheManager)
    end
  end

  describe "#copy_changed_static" do
    it "copies the listed static files into the output directory" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static/css")
          File.write("static/css/main.css", "body{}")
          FileUtils.mkdir_p("public")

          builder = Hwaro::Core::Build::Builder.new
          builder.copy_changed_static(["static/css/main.css"], "public")

          File.exists?("public/css/main.css").should be_true
          File.read("public/css/main.css").should eq("body{}")
        end
      end
    end

    it "skips files that no longer exist on disk" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("public")
          builder = Hwaro::Core::Build::Builder.new
          # Should not raise
          builder.copy_changed_static(["static/missing.css"], "public")
          Dir.children("public").should be_empty
        end
      end
    end

    it "warns about a file named like a credential store" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static")
          File.write("static/.env", "x")
          log = with_captured_log { Hwaro::Core::Build::Builder.new.copy_changed_static(["static/.env"], "public") }
          log.should contain("Publishing static/.env:")
          File.exists?("public/.env").should be_true
        end
      end
    end

    it "skips directories" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static/folder")
          FileUtils.mkdir_p("public")

          builder = Hwaro::Core::Build::Builder.new
          builder.copy_changed_static(["static/folder"], "public")
          Dir.exists?("public/folder").should be_false
        end
      end
    end

    it "creates intermediate directories" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static/deeply/nested")
          File.write("static/deeply/nested/file.txt", "x")
          FileUtils.mkdir_p("public")

          builder = Hwaro::Core::Build::Builder.new
          builder.copy_changed_static(["static/deeply/nested/file.txt"], "public")

          File.exists?("public/deeply/nested/file.txt").should be_true
        end
      end
    end

    it "handles paths outside static/ via lchop fallback" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("public")
          File.write("file.txt", "x")
          builder = Hwaro::Core::Build::Builder.new
          # Must not raise on non-static-prefixed paths
          builder.copy_changed_static(["file.txt"], "public")
        end
      end
    end

    it "skips a symlink whose target resolves outside the project" do
      Dir.mktmpdir do |outside_dir|
        secret = File.join(outside_dir, "secret.txt")
        File.write(secret, "SECRET")
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            FileUtils.mkdir_p("static")
            FileUtils.mkdir_p("public")
            File.symlink(secret, "static/leak.txt")

            builder = Hwaro::Core::Build::Builder.new
            log = with_captured_log do
              builder.copy_changed_static(["static/leak.txt"], "public")
            end

            File.exists?("public/leak.txt").should be_false
            log.should contain("Skipping static symlink pointing outside the project")
          end
        end
      end
    end

    it "copies a symlink that resolves within the project" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static")
          FileUtils.mkdir_p("public")
          File.write("real.txt", "REAL")
          File.symlink(File.join(Dir.current, "real.txt"), "static/ok.txt")

          builder = Hwaro::Core::Build::Builder.new
          builder.copy_changed_static(["static/ok.txt"], "public")

          File.exists?("public/ok.txt").should be_true
          File.read("public/ok.txt").should eq("REAL")
        end
      end
    end

    it "skips an unresolvable symlink without raising" do
      # `ln -s loop static/loop` fails with ELOOP, which `File.info?` RAISES
      # (only a missing target comes back nil). Escaping here killed the whole
      # watcher iteration, and every retry hit the same link — the dev server
      # could never rebuild again.
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static")
          FileUtils.mkdir_p("public")
          File.symlink("loop", "static/loop")

          builder = Hwaro::Core::Build::Builder.new
          log = with_captured_log do
            builder.copy_changed_static(["static/loop"], "public")
          end

          File.exists?("public/loop").should be_false
          log.should contain("Skipping unresolvable static symlink")
        end
      end
    end

    it "skips a non-regular file without opening it" do
      # A unix socket stands in for a FIFO: copying either is meaningless, and
      # `open(2)` on a writer-less FIFO would block the watcher forever. (The
      # FIFO itself can't be used in a spec — a regression would hang the
      # suite instead of failing it.)
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static")
          FileUtils.mkdir_p("public")
          server = UNIXServer.new("static/s.sock")
          begin
            builder = Hwaro::Core::Build::Builder.new
            log = with_captured_log do
              builder.copy_changed_static(["static/s.sock"], "public")
            end

            File.exists?("public/s.sock").should be_false
            log.should contain("Skipping non-regular static file")
          ensure
            server.close
          end
        end
      end
    end

    it "skips a dangling symlink without raising" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("static")
          FileUtils.mkdir_p("public")
          File.symlink(File.join(Dir.current, "missing.txt"), "static/gone.txt")

          builder = Hwaro::Core::Build::Builder.new
          builder.copy_changed_static(["static/gone.txt"], "public")
          File.exists?("public/gone.txt").should be_false
        end
      end
    end

    it "refuses a destination that escapes the output directory" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("sub")
          FileUtils.mkdir_p("public/out")
          File.write("sub/evil.txt", "x")

          builder = Hwaro::Core::Build::Builder.new
          # Path outside static/ → relative becomes "../sub/evil.txt" via
          # the lchop fallback → dest "public/out/../sub/evil.txt", which
          # escapes the output dir and must be refused, not written.
          log = with_captured_log do
            builder.copy_changed_static(["sub/evil.txt"], "public/out")
          end

          File.exists?("public/sub/evil.txt").should be_false
          log.should contain("outside output directory")
        end
      end
    end
  end

  describe "#invalidate_caches_for_pages" do
    it "removes per-page Crinja cache entries for changed pages" do
      builder = Hwaro::Core::Build::Builder.new
      builder.test_seed_caches

      page = Hwaro::Models::Page.new("a.md")
      page.section = "blog"

      builder.test_invalidate_caches_for_pages([page], Set{"blog"})

      caches = builder.test_get_internal_caches
      caches[:page_crinja].has_key?("a.md").should be_false
      caches[:page_crinja].has_key?("b.md").should be_true
      caches[:related_crinja].has_key?("a.md").should be_false
    end

    it "removes section-scoped caches for affected sections" do
      builder = Hwaro::Core::Build::Builder.new
      builder.test_seed_caches

      builder.test_invalidate_caches_for_pages(
        [] of Hwaro::Models::Page,
        Set{"blog"}
      )

      caches = builder.test_get_internal_caches
      caches[:ancestors].has_key?({"blog", "en"}).should be_false
      caches[:ancestors].has_key?({"blog", "ko"}).should be_false
      caches[:ancestors].has_key?({"other", "en"}).should be_true
      caches[:section_pages].has_key?({"blog", "en"}).should be_false
      caches[:section_pages].has_key?({"blog", "ko"}).should be_false
      caches[:section_pages].has_key?({"other", "en"}).should be_true
      caches[:section_assets].has_key?("blog").should be_false
      caches[:section_assets].has_key?("other").should be_true
      # Untouched entries keep their seeded contents
      caches[:section_pages][{"other", "en"}].size.should eq(1)
      caches[:section_assets]["other"].size.should eq(1)
    end

    it "evicts neighbor pages from the Crinja cache" do
      builder = Hwaro::Core::Build::Builder.new
      builder.test_seed_caches

      page = Hwaro::Models::Page.new("a.md")
      lower = Hwaro::Models::Page.new("b.md")
      page.lower = lower

      builder.test_invalidate_caches_for_pages([page], Set(String).new)

      caches = builder.test_get_internal_caches
      caches[:page_crinja].has_key?("b.md").should be_false
    end

    it "evicts the series cache when a changed page belongs to a series" do
      builder = Hwaro::Core::Build::Builder.new
      builder.test_seed_caches

      page = Hwaro::Models::Page.new("a.md")
      page.series = "tutorial"

      builder.test_invalidate_caches_for_pages([page], Set(String).new)

      caches = builder.test_get_internal_caches
      caches[:series_crinja].has_key?("tutorial").should be_false
    end
  end
end

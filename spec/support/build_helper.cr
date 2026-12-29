require "../spec_helper"

# =============================================================================
# Shared helper for functional tests.
#
# Sets up a minimal project skeleton in a temp directory, runs Builder#run,
# and yields the temp dir (plus the builder, for examples that inspect its
# state or drive a serve-style rebuild) so the caller can assert on files.
# =============================================================================

def build_site(
  config_toml : String,
  content_files : Hash(String, String) = {} of String => String,
  template_files : Hash(String, String) = {} of String => String,
  static_files : Hash(String, String) = {} of String => String,
  data_files : Hash(String, String) = {} of String => String,
  output_dir : String = "public",
  drafts : Bool = false,
  minify : Bool = false,
  highlight : Bool = false,
  cache : Bool = false,
  parallel : Bool = false,
  stream : Bool = false,
  memory_limit : String? = nil,
  &
)
  Dir.mktmpdir do |dir|
    Dir.cd(dir) do
      # config
      File.write("config.toml", config_toml)

      # content
      content_files.each do |path, body|
        full = File.join("content", path)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, body)
      end

      # templates
      template_files.each do |path, body|
        full = File.join("templates", path)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, body)
      end

      # static
      static_files.each do |path, body|
        full = File.join("static", path)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, body)
      end

      # data
      data_files.each do |path, body|
        full = File.join("data", path)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, body)
      end

      builder = Hwaro::Core::Build::Builder.new

      # Register all content hooks (markdown, SEO, taxonomy)
      Hwaro::Content::Hooks.all.each do |hookable|
        builder.register(hookable)
      end

      builder.run(Hwaro::Config::Options::BuildOptions.new(
        output_dir: output_dir,
        drafts: drafts,
        minify: minify,
        parallel: parallel,
        cache: cache,
        highlight: highlight,
        verbose: false,
        profile: false,
        stream: stream,
        memory_limit: memory_limit,
      ))

      yield dir, builder
    end
  end
end

# Spec-only access to the builder's lifecycle so examples can register
# ad-hoc hooks without a Hookable.
class Hwaro::Core::Build::Builder
  def test_lifecycle : Hwaro::Core::Lifecycle::Manager
    @lifecycle
  end
end

# Minimal config used by most tests
BASIC_CONFIG = <<-TOML
  title = "Test Site"
  base_url = "http://localhost"
  TOML

# Give the first build a stable input stamp outside Cache's racy window.
# A later File.write advances it even on a filesystem with coarse timestamps.
def backdate_cache_input(path : String)
  stamp = Time.utc(2020, 1, 1)
  File.utime(stamp, stamp, path)
end

# Change only the timestamp: changing the output size itself invalidates
# a cache hit. A rewrite replaces this old timestamp even on coarse clocks.
OUTPUT_MARKER_TIME = Time.utc(2020, 1, 1)

def mark_cached_output(path : String)
  File.utime(OUTPUT_MARKER_TIME, OUTPUT_MARKER_TIME, path)
end

def expect_cached_output(path : String)
  File.info(path).modification_time.should eq(OUTPUT_MARKER_TIME)
end

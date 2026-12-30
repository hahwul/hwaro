require "./unit_helper"
require "../../src/assets/sass"
require "../../src/utils/css_minifier"

# Sass compilation helpers shared by spec/unit/assets/sass.

# Compile one stylesheet source with the default (filesystem) loader.
def compile(scss : String, path : String = "test.scss") : String
  Hwaro::Assets::Sass.compile(scss, path)
end

# Compile `entry` out of a tree of `path => source` written into a temp
# project root, so `@import` / `@use` / `@forward` resolve like real files.
def compile_with(files : Hash(String, String), entry : String) : String
  Dir.mktmpdir do |dir|
    files.each do |path, content|
      full = File.join(dir, path)
      Dir.mkdir_p(File.dirname(full))
      File.write(full, content)
    end
    Hwaro::Assets::Sass.compile(files[entry], path: entry, root: dir)
  end
end

# Start close to a cumulative limit, as if earlier statements had already
# consumed part of the budget. Exercise the real parser, evaluator and limits
# without first retaining a million CSS nodes or processing gigabytes of text.
class Hwaro::Assets::Sass::Evaluator
  def self.evaluate_with_budget(source : String, *, iterations : Int32? = nil,
                                calls : Int32? = nil, steps : Int32? = nil,
                                output_bytes : Int32? = nil, extend_bytes : Int32? = nil)
    sheet = Hwaro::Assets::Sass::Parser.parse(source, "test.scss")
    evaluator = new(Hwaro::Assets::Sass::Importer.new(Dir.current), "test.scss")
    evaluator.loop_iterations = (MAX_LOOP_ITERATIONS - iterations).to_i64 if iterations
    evaluator.calls = MAX_CALLS - calls if calls
    evaluator.steps = MAX_STEPS - steps if steps
    evaluator.output_bytes = MAX_OUTPUT_BYTES - output_bytes if output_bytes
    evaluator.extend_bytes = MAX_EXTEND_BYTES - extend_bytes if extend_bytes
    evaluator.evaluate(sheet)
  end

  protected setter loop_iterations, calls, steps, output_bytes, extend_bytes
end

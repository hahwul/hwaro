require "./markdown_engine"
require "../utils/errors"

module Hwaro::Content::MarkdownBackend
  # Process-wide choice, read once before any workers start. During the
  # compatibility trial a native render never retries through Markd.
  private ENGINE = ENV["HWARO_MARKDOWN_ENGINE"]? || "markd"

  def self.native? : Bool
    case ENGINE
    when "native" then true
    when "markd"  then false
    else
      raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
        message: "HWARO_MARKDOWN_ENGINE must be 'markd' or 'native'.")
    end
  end

  # Preserve existing Markd cache keys. Changing engine in either direction
  # invalidates a warm build, even if the project configuration is unchanged.
  def self.cache_suffix : String
    native? ? "-markdown:native-1" : ""
  end
end

require "digest/sha256"
require "json"
require "../utils/digest_utils"

module Hwaro::Services
  # A single doctor run. Only the review flag creates this collector.
  # Use the parsed content already in hand, independent of checkout history.
  class TranslationReview
    record Pair, source : String, translation : String, status : String, fingerprint : String, reason : String? = nil do
      include JSON::Serializable
    end

    getter by_language = {} of String => Array(Pair)
    @fingerprints = {} of String => String
    @markers = {} of String => String
    @originals = {} of String => String

    # Callers can reuse a collector across doctor runs. A removed marker
    # must become unknown and a deleted pair must disappear entirely.
    def reset : Nil
      @by_language.clear
      @fingerprints.clear
      @markers.clear
      @originals.clear
    end

    def observe(file : String, language : String?, data) : Nil
      if language
        # A present non-string marker (including false) is malformed,
        # distinct from a translation with no review marker yet.
        if data[:extra].has_key?("reviewed_source")
          @markers[file] = data[:extra]["reviewed_source"].as?(String) || ""
        end
      else
        # v1 tracks authored text. Ignore dates, ordering, locale-specific
        # metadata and differences between LF and CRLF checkouts.
        digest = Digest::SHA256.new
        {data[:title], data[:description] || "", data[:content]}.each do |field|
          Utils::DigestUtils.update_length_prefixed(digest, field.gsub("\r\n", "\n"))
        end
        @fingerprints[file] = "v1:#{digest.hexfinal}"
      end
    end

    # TranslationLink identifies its target by URL. Only index the default
    # language's winning files after the publication and collision checks.
    def index_originals(entries, unwritten : Set(String), losers : Set(String)) : Nil
      entries.each do |page, file|
        next if page.language || !page.render || page.unlisted || page.has_redirect?
        next if unwritten.includes?(page.path) || losers.includes?(page.path)
        @originals[page.url] = file
      end
    end

    def compare(language : String, translation : String, source_url : String) : Nil
      return unless source = @originals[source_url]?
      return unless fingerprint = @fingerprints[source]?
      marker = @markers[translation]?
      status = if marker == fingerprint
                 "current"
               elsif marker && marker.matches?(/\Av1:[0-9a-f]{64}\z/)
                 "changed"
               else
                 "unknown"
               end
      reason = unknown_reason(marker) if status == "unknown"
      (@by_language[language] ||= [] of Pair) << Pair.new(source, translation, status, fingerprint, reason)
    end

    private def unknown_reason(marker : String?) : String
      return "unreviewed" unless marker
      # A future version may use a different payload format.
      if !marker.starts_with?("v1:") && marker.matches?(/\Av(?:0|[1-9][0-9]*):\S+\z/)
        return "unsupported_version"
      end
      "invalid_marker"
    end
  end
end

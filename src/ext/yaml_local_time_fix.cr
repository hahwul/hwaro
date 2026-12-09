# Patch for the stdlib YAML timestamp parser — kept here with the other
# vendored-library fixes.
#
# `Time::Format::YAML_DATE.parse?` resolves a timestamp with no zone
# (`date: 2024-03-05`, `date: 2024-03-05 10:00:00`) in UTC, while TOML
# local dates and every quoted/JSON date string are read in the machine's
# local zone. So the same front matter meant a different instant per format:
# in a +09:00 zone a YAML post dated today was in the future and hidden while
# its TOML twin published, JSON-LD offsets differed, and `tool convert`
# shifted the instant. Zone-less YAML timestamps now use the local zone, the
# TOML rule; `Z` and written offsets are kept exactly as before.

require "yaml"
require "../utils/date_utils"

module Time::Format::YAML_DATE # ameba:disable Naming/TypeNames -- stdlib name
  def self.parse?(string) : Time?
    parser = Parser.new(string)
    if parser.yaml_date_time?
      parser.time(Time::Location.local) rescue nil
    end
  end
end

module YAML
  def self.parse_for_frontmatter_edit(input : String) : Any
    FrontmatterEditParser.new(input, &.parse)
  end

  private class FrontmatterEditParser < Schema::Core::Parser
    def new_scalar : Any
      literal = @pull_parser.value
      preserve_local_date(super, literal)
    end

    def process_tag(tag, &)
      literal = @pull_parser.value if tag == "tag:yaml.org,2002:timestamp"
      super(tag) do |value|
        yield(literal ? preserve_local_date(value, literal) : value)
      end
    end

    private def preserve_local_date(value : Any, literal : String) : Any
      return value unless time = value.raw.as?(Time)

      parser = Time::Format::Parser.new(literal)
      return value unless parser.yaml_date_time?
      date_only = literal.strip.matches?(/\A\d{4}-\d{1,2}-\d{1,2}\z/)
      location = date_only ? Hwaro::Utils::DateUtils::LOCAL_DATE_LITERAL : Hwaro::Utils::DateUtils::LOCAL_DATETIME_LITERAL
      # Keep the original offset so distinct timestamp keys stay distinct
      # when YAML builds a mapping before the edit is written.
      Any.new(parser.time(Time::Location.fixed(location.name, time.offset)))
    rescue Time::Error | ArgumentError
      value
    end
  end
end

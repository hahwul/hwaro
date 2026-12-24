# Environment variable substitution for config files and templates
#
# Supports:
# - ${VAR} or $VAR - substitute with env var value
# - ${VAR:-default} - substitute with default if VAR is unset or empty
# - Warns on missing env vars without defaults

require "toml"

module Hwaro
  module Utils
    module EnvSubstitutor
      # Combined regex: matches ${VAR}, ${VAR:-default}, or bare $VAR in a single pass.
      # This avoids double-substitution where a replaced value could contain $-patterns.
      #
      # Group 1: braced var name          (from ${VAR} or ${VAR:-default})
      # Group 2: default value            (from ${VAR:-default}, nil when absent)
      # Group 3: bare var name            (from $VAR)
      #
      # NOTE: Nested ${...} in default values is not supported.
      # Default values may contain `}` as long as it's inside balanced braces.
      PATTERN = /\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*(?:\{[^}]*\}[^}]*)*))?\}|\$([A-Za-z_][A-Za-z0-9_]*)\b/

      # Substitute environment variables in the given string.
      # Returns the substituted string and a list of missing variable names.
      #
      # Semantics (aligned with POSIX shell):
      # - ${VAR}          → value if set (even empty), original text + warning if unset
      # - ${VAR:-default} → value if set AND non-empty, otherwise default
      # - $VAR            → value if set (even empty), original text + warning if unset
      def self.substitute(input : String) : {String, Array(String)}
        missing = Set(String).new

        result = input.gsub(PATTERN) do |match|
          braced_name = $1?
          default_value = $2?
          bare_name = $3?

          if braced_name
            has_default = match.includes?(":-")
            env_value = ENV[braced_name]?

            if has_default
              # ${VAR:-default} — use default when unset or empty
              if env_value && !env_value.empty?
                env_value
              else
                default_value || ""
              end
            else
              # ${VAR} — substitute if set (even empty), warn if unset
              if !env_value.nil?
                env_value
              else
                missing.add(braced_name)
                match
              end
            end
          elsif bare_name
            # $VAR — substitute if set (even empty), warn if unset
            env_value = ENV[bare_name]?

            if !env_value.nil?
              env_value
            else
              missing.add(bare_name)
              match
            end
          else
            match
          end
        end

        {result, missing.to_a}
      end

      # Where a placeholder sits in a TOML document, which decides how its
      # value is inserted (see `substitute_toml`).
      private enum TomlContext
        Bare    # a bare value or key: inserted as TOML source
        Basic   # inside "..." or """...""": escaped
        Literal # inside '...' or '''...''': verbatim, unless it would end the string
      end

      # Substitute placeholders in a TOML document without letting a value
      # change its TOML syntax. `substitute` splices text blindly, which
      # config loading cannot afford: a value holding `"` broke the load, a
      # `\` was re-read as an escape (`C:\new` turned into a newline) and a
      # `$VAR` in a `#` comment was substituted and warned about.
      #
      # - inside a basic string an environment value is escaped, so it lands
      #   as exactly the characters the variable holds;
      # - a `${VAR:-default}` default is inserted as written: it is TOML the
      #   author already escaped;
      # - a bare placeholder (`paginate = ${N}`) is still inserted raw, so
      #   numbers, booleans and whole values keep working;
      # - comments are never substituted.
      #
      # `lookup` answers a variable's value (nil when unset). It is a parameter
      # for a caller that must judge a document under an environment other than
      # this process's (see `Scaffolds::Remote.dangerous_settings`).
      #
      # `unfit` stands in for a value a literal string cannot hold, for a
      # caller that may not need it; without one such a value is an error.
      def self.substitute_toml(input : String, lookup : String -> String? = ->(name : String) { ENV[name]? }, *, unfit : String? = nil) : {String, Array(String)}
        missing = Set(String).new
        output = replace_in_toml(input) { |m, delimiter| resolve_toml(m, missing, delimiter, lookup, unfit) }
        {output, missing.to_a}
      end

      # A default that means the same wherever it stands: nothing in it can
      # end a string, start a comment or open a table.
      PLAIN_DEFAULT_RE = /\A[\w \t.:\/@,+%?&;()~*!-]*+\z/

      # The first `${VAR:-default}` whose default does not stay inside the
      # string or value it stands in, or nil. Such a default changes what the
      # rest of the document means, and only while VAR is unset.
      #
      # `replace_in_toml` and the TOML parser can disagree about where a
      # string ends, and then a default judged harmless in one kind of string
      # closes another. So the parser has the last word: each default is
      # replaced by a marker that a basic string, a literal string and a bare
      # value read differently, and has to come back as the kind it was
      # judged as. The markers are random, or the document could contain them.
      def self.uncontained_default(input : String) : String?
        nonce = Random::Secure.hex(8)
        number = Random::Secure.rand(100_000_000_000_000_000_i64..900_000_000_000_000_000_i64)
        index = 0
        judged = [] of {String, String, Int32}
        probe = replace_in_toml(input) do |m, delimiter|
          index += 1
          if default = m[2]?
            return m[0] unless contained_default?(default, delimiter)
            judged << {m[0], delimiter, index} unless default.matches?(PLAIN_DEFAULT_RE)
          end
          delimiter.empty? ? (number + index).to_s : "\\u0048#{nonce}#{index};"
        end
        return if judged.empty?

        numbers = Set(Int64).new
        text = String.build do |io|
          collect_leaves(TOML::Any.new(TOML.parse(probe)), io, numbers)
        rescue
          return judged.first[0]
        end
        judged.each do |(placeholder, delimiter, at)|
          kept = case delimiter[0]?
                 when nil then numbers.includes?(number + at)
                 when '"' then text.includes?("H#{nonce}#{at};")
                 else          text.includes?("\\u0048#{nonce}#{at};")
                 end
          return placeholder unless kept
        end
        nil
      end

      private def self.collect_leaves(node : TOML::Any, io : IO, numbers : Set(Int64)) : Nil
        case raw = node.raw
        when Hash
          raw.each do |key, value|
            io << key << '\n'
            collect_leaves(value, io, numbers)
          end
        when Array  then raw.each { |value| collect_leaves(value, io, numbers) }
        when String then io << raw << '\n'
        when Int64  then numbers << raw
        end
      end

      private def self.contained_default?(default : String, delimiter : String) : Bool
        case delimiter
        when "\""     then default.matches?(/\A(?:[^"\\\n]|\\.)*+\z/)
        when "\"\"\"" then default.matches?(/\A(?:[^"\\]|\\[\s\S])*+\z/)
        when "'"      then !default.matches?(/['\n]/)
        when "'''"    then !default.includes?('\'')
        else
          # A bare key, or values complete on their own: on one line, so a
          # `#` cannot comment out what follows.
          return true if default.matches?(/\A[\w.\-]*\z/)
          return false if default.includes?('\n')
          begin
            # The second form catches `1] #`, which only looks complete.
            TOML.parse("x = [#{default}]").keys == ["x"] && TOML.parse("x = [#{default}\n]").keys == ["x"]
          rescue
            false
          end
        end
      end

      # `input` with every placeholder outside a comment replaced by what the
      # block returns for its match and the delimiter of the string around it
      # (empty outside strings).
      private def self.replace_in_toml(input : String, & : Regex::MatchData, String -> String) : String
        bytes = input.to_slice
        size = bytes.size
        String.build(input.bytesize) do |io|
          i = 0
          # `delimiter` is the closing quote run of the string we are in
          # ("", "\"", "'", "\"\"\"" or "'''"); empty outside strings.
          delimiter = ""
          while i < size
            byte = bytes[i]
            if delimiter.empty?
              case byte
              when '#'.ord
                line_end = input.byte_index('\n', i) || size
                io.write(bytes[i, line_end - i])
                i = line_end
                next
              when '"'.ord, '\''.ord
                quote = byte.unsafe_chr
                delimiter = input.byte_slice(i, 3) == quote.to_s * 3 ? quote.to_s * 3 : quote.to_s
                io << delimiter
                i += delimiter.bytesize
                next
              end
            else
              if delimiter.starts_with?('"') && byte == '\\'.ord
                # An escape: copy it and the escaped byte untouched.
                io.write(bytes[i, Math.min(2, size - i)])
                i += 2
                next
              end
              if input.byte_slice(i, delimiter.bytesize) == delimiter
                stop = i + delimiter.bytesize
                # Up to two quotes before the closing three are part of the
                # string (`"""say "hi""""`).
                if delimiter.bytesize == 3
                  2.times { stop += 1 if bytes[stop]? == byte }
                end
                io.write(bytes[i, stop - i])
                i = stop
                delimiter = ""
                next
              end
              # An unterminated "…" ends at the line; let the TOML parser
              # report it rather than carrying string state on. A '…' goes on:
              # the parser reads a newline in it as text.
              delimiter = "" if byte == '\n'.ord && delimiter == "\""
            end

            if byte == '$'.ord && (m = PATTERN.match_at_byte_index(input, i)) && m.byte_begin(0) == i
              io << yield(m, delimiter)
              i = m.byte_end(0)
              next
            end

            io.write_byte(byte)
            i += 1
          end
        end
      end

      # One placeholder's replacement: the same POSIX-shell semantics as
      # `substitute`, with an environment value escaped for a basic string.
      private def self.resolve_toml(m : Regex::MatchData, missing : Set(String), delimiter : String, lookup : String -> String?, unfit : String? = nil) : String
        context = if delimiter.empty?
                    TomlContext::Bare
                  elsif delimiter.starts_with?('"')
                    TomlContext::Basic
                  else
                    TomlContext::Literal
                  end
        name = m[1]? || m[3]
        env_value = lookup.call(name)
        if m[1]? && m[0].includes?(":-")
          return escape_toml_value(env_value, context, delimiter, unfit) if env_value && !env_value.empty?
          return m[2]? || ""
        end
        if env_value.nil?
          missing.add(name)
          return m[0]
        end
        escape_toml_value(env_value, context, delimiter, unfit)
      end

      def self.unfit_value_error : Hwaro::HwaroError
        Hwaro::HwaroError.new(
          Hwaro::Errors::HWARO_E_CONFIG,
          "cannot insert an environment value into a literal TOML string because it would end the string",
          "Put the placeholder in a double-quoted string so the value can be escaped.",
        )
      end

      private def self.escape_toml_value(value : String, context : TomlContext, delimiter : String, unfit : String?) : String
        return unfit || raise unfit_value_error if context.literal? && literal_value_breaks?(value, delimiter)
        return value unless context.basic?
        String.build(value.bytesize) do |io|
          value.each_char do |char|
            case char
            when '\\' then io << "\\\\"
            when '"'  then io << "\\\""
            when '\n' then io << "\\n"
            when '\r' then io << "\\r"
            when '\t' then io << "\\t"
            else
              if char.ascii_control?
                io << "\\u" << char.ord.to_s(16).rjust(4, '0')
              else
                io << char
              end
            end
          end
        end
      end

      # A literal TOML string has no escapes. A closer or, in a single-line
      # literal, a newline lets the value change the rest of the document.
      private def self.literal_value_breaks?(value : String, delimiter : String) : Bool
        case delimiter
        when "'" then value.includes?('\'') || value.includes?('\n')
          # A quote at either end can join quotes beside the placeholder.
        when "'''" then value.includes?("'''") || value.starts_with?('\'') || value.ends_with?('\'')
        else            false
        end
      end

      # Substitute and log warnings for missing variables
      def self.substitute_with_warnings(input : String, source : String = "config") : String
        result, missing = substitute_toml(input)
        warn_missing(missing, source)
        result
      end

      def self.warn_missing(names : Array(String), source : String) : Nil
        names.each do |var_name|
          Logger.warn "Environment variable '#{var_name}' is not set (referenced in #{source})"
        end
      end

      # The document `substitute_toml` parses, but for a caller that hands its
      # strings to a shell: there a set variable stays a placeholder. A default
      # is the author's own text, so it is written in as it always was, unless
      # the variable is one Hwaro sets for the command. Also returns the unset
      # names among the ones substituted.
      def self.keep_in_strings(input : String) : {String, Array(String)}
        lookup = ->(name : String) { ENV[name]? }
        missing = Set(String).new
        output = replace_in_toml(input) do |m, delimiter|
          next resolve_toml(m, missing, delimiter, lookup) if delimiter.empty?
          next m[0] unless default = m[2]?
          name = m[1]
          next "${#{name}}" unless (ENV[name]? || "").empty?
          name.starts_with?(DEPLOY_PREFIX) && contained_default?(default, delimiter) ? m[0] : default
        end
        {output, missing.to_a}
      end

      # Variables a deploy command gets from Hwaro, unset until it runs.
      DEPLOY_PREFIX = "HWARO_DEPLOY_"

      # What makes cmd.exe read a value as more than text.
      CMD_SPECIAL_RE = /[&|<>^"%!\r\n]/

      # `command` with the values of set variables written in, for cmd.exe. A
      # value it would act on stays out: the placeholder is left as written.
      def self.fill_cmd_command(command : String, label : String) : String
        command.gsub(PATTERN) do |placeholder|
          name = $~[1]? || $~[3]
          value = ENV[name]?
          next $~[2]? || "" if (value.nil? || value.empty?) && placeholder.includes?(":-")
          next placeholder unless value
          next value unless value.matches?(CMD_SPECIAL_RE)
          Logger.warn "#{label}: the value of #{name} holds a character cmd.exe acts on, so it was not written into the command. Read the variable from a script the command runs."
          placeholder
        end
      end
    end
  end
end

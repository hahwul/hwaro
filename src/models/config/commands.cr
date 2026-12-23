# Config section — the shell commands of config.toml (`[build] hooks.*` and
# `[[deployment.targets]] command`) keep their `$VAR` for the shell.
#
# Parts only reopen Models / Config: no requires, no load-time statements.
module Hwaro
  module Models
    class Config
      # Read `path` with its environment placeholders filled in.
      #
      # A value pasted into a command becomes shell source: `$(…)` or `;` in a
      # branch name or a commit title would run. The variable reaches the
      # command through the environment instead, so the shell reads it as data.
      private def self.load_toml(path : String) : Hash(String, TOML::Any)
        content = read_config_file(path)
        # A command does not need its values written in, so one that does not
        # fit is an error only if it is still there afterwards.
        unfit = "hwaro-env-#{Random::Secure.hex(8)}"
        text, missing = Utils::EnvSubstitutor.substitute_toml(content, unfit: unfit)
        begin
          raw = parse_toml(text, path)
        rescue ex
          Utils::EnvSubstitutor.warn_missing(missing, path)
          raise ex
        end
        missing = restore_command_variables(raw, content, missing, path) if content.includes?('$')
        Utils::EnvSubstitutor.warn_missing(missing, path)
        each_text(raw) { |value| raise Utils::EnvSubstitutor.unfit_value_error if value.includes?(unfit) } if text.includes?(unfit)
        raw
      end

      # Put the commands back as written. Returns the names of `missing` still
      # worth a warning: a shell variable the command sets itself is not.
      private def self.restore_command_variables(raw : Hash(String, TOML::Any), content : String, missing : Array(String), path : String) : Array(String)
        slots = command_slots(raw)
        return missing if slots.empty?

        text, bare = Utils::EnvSubstitutor.keep_in_strings(content)
        written = begin
          parse_toml(text, path)
        rescue Hwaro::HwaroError
          raise unreadable_command!("a command", path)
        end
        written_slots = command_slots(written)
        commands = [] of String
        slots.each do |(label, table, key)|
          _, source, _ = written_slots.find { |slot| slot[0] == label } || raise unreadable_command!(label, path)
          value = source[key]
          lines = [value.as_s?].compact.concat((value.as_a? || [] of TOML::Any).compact_map(&.as_s?))
          commands.concat(lines)
          lines.each { |line| warn_quoted_variables(line, label) }
          table[key] = {{ flag?(:windows) }} ? cmd_value(value, label) : value
          source.delete(key)
        end

        elsewhere = bare.to_set
        each_text(written) do |value|
          value.scan(Utils::EnvSubstitutor::PATTERN) { |m| elsewhere << (m[1]? || m[3]) }
        end
        missing.select do |name|
          elsewhere.includes?(name) || commands.any? { |line| reads_unset_variable?(line, name) }
        end
      end

      private def self.unreadable_command!(label : String, path : String) : Hwaro::HwaroError
        Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: "Cannot tell the environment variables of #{label} in #{path} from its text.",
          hint: "Write the setting's name without a variable.",
        )
      end

      # Every command setting of a document: its name for messages, the table
      # that holds it and its key there.
      private def self.command_slots(raw : Hash(String, TOML::Any)) : Array({String, Hash(String, TOML::Any), String})
        slots = [] of {String, Hash(String, TOML::Any), String}
        if hooks = raw["build"]?.try(&.as_h?).try(&.["hooks"]?).try(&.as_h?)
          {"pre", "post"}.each { |key| slots << {"[build] hooks.#{key}", hooks, key} if hooks.has_key?(key) }
        end
        if targets = raw["deployment"]?.try(&.as_h?).try(&.["targets"]?).try(&.as_a?)
          targets.each_with_index do |target, index|
            next unless table = target.as_h?
            slots << {"[[deployment.targets]] ##{index + 1} command", table, "command"} if table.has_key?("command")
          end
        end
        slots
      end

      # Every key and string of `root`. Iterative for the reason given at
      # `reject_null_bytes!`.
      private def self.each_text(root : Hash(String, TOML::Any), & : String ->) : Nil
        pending = [TOML::Any.new(root)]
        while node = pending.pop?
          case raw = node.raw
          when Hash
            raw.each do |key, value|
              yield key
              pending << value
            end
          when Array  then pending.concat(raw)
          when String then yield raw
          end
        end
      end

      # `HWARO_DEPLOY_*` is set for the command, and a loop or assignment
      # names a variable of its own.
      private def self.reads_unset_variable?(command : String, name : String) : Bool
        return false if name.starts_with?(Utils::EnvSubstitutor::DEPLOY_PREFIX)
        return false unless command.scan(Utils::EnvSubstitutor::PATTERN).any? { |m| (m[1]? || m[3]?) == name }
        !command.matches?(/\b#{name}=|\b(?:for|read|local|export)\b[^;|&]*\b#{name}\b/)
      end

      # Single quotes hide `$` from the shell. The value used to be pasted in
      # there, so say why the command now sees the name.
      private def self.warn_quoted_variables(command : String, label : String) : Nil
        return if {{ flag?(:windows) }}
        quote = nil.as(Char?)
        i = 0
        while i < command.size
          char = command[i]
          case char
          when '\\' then i += 1 unless quote == '\''
          when '#'
            # A comment, where an apostrophe opens nothing.
            i = command.index('\n', i) || break if quote.nil? && (i == 0 || command[i - 1].whitespace?)
          when '\'', '"'
            if quote.nil?
              quote = char
            elsif quote == char
              quote = nil
            end
          when '$'
            if quote == '\'' && (m = Utils::EnvSubstitutor::PATTERN.match(command, i)) && m.begin(0) == i
              name = m[1]? || m[3]
              if ENV.has_key?(name)
                Logger.warn "#{label}: $#{name} stands in single quotes, where the shell does not expand it. Use double quotes."
              end
            end
          end
          i += 1
        end
      end

      # cmd.exe does not know `$VAR`, so there the value is still written into
      # the command, unless it holds a character cmd.exe acts on.
      private def self.cmd_value(value : TOML::Any, label : String) : TOML::Any
        if line = value.as_s?
          TOML::Any.new(Utils::EnvSubstitutor.fill_cmd_command(line, label))
        elsif list = value.as_a?
          TOML::Any.new(list.map { |item| cmd_value(item, label).as(TOML::Any) })
        else
          value
        end
      end
    end
  end
end

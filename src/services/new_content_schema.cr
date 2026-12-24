require "../content/front_matter_schema"
require "../core/build/builder"
require "../utils/frontmatter_writer"

module Hwaro
  module Services
    # Preflight a new page using the same front-matter and cascade rules as build.
    module NewContentSchema
      extend self

      alias Prompt = Proc(Models::ContentSchemaField, String?)

      class Cancelled < Exception
      end

      FIELD_HINT = "Use --field KEY=VALUE for schema fields, or fix the archetype. Use JSON for array and table values."

      def rule_for(config : Models::Config?, path : String, name : String) : Models::ContentSchemaConfig?
        return unless config
        return if config.content_schema.empty? || name == "_index"
        relative = Path[path].relative_to("content").to_s
        directory = File.dirname(relative)
        section = name == "index" ? File.dirname(directory) : directory
        Content::FrontMatterSchema.rule_for(config, section == "." ? "" : section)
      end

      def apply(config : Models::Config?, rule : Models::ContentSchemaConfig?, path : String, language : String?,
                source : String, raw_fields : Hash(String, String), prompt : Prompt?) : String
        if config && rule
          relative = Path[path].relative_to("content").to_s
          apply_rule(config, rule, path, relative, language, source, raw_fields, prompt)
        elsif raw_fields.empty?
          source
        else
          raise field_error("#{path}: no content schema matches this page.")
        end
      end

      def omit_archetype_option_placeholders(source : String, marked_front : String, marker : String) : String
        return source unless detected = Utils::FrontmatterScanner.detect(marked_front)
        dialect, block = detected
        marked = case dialect
                 when :yaml then YAML.parse(block)
                 when :json then JSON.parse(block)
                 else            return source
                 end
        return source unless marked.as_h?
        keys = [] of String
        keys << "description" if marked["description"]?.try(&.as_s?) == marker
        tags = marked["tags"]?.try(&.as_a?)
        keys << "tags" if tags && tags.size == 1 && tags.first.as_s? == marker
        return source if keys.empty?

        edit_front_matter(source, "archetype", dialect) do |root|
          keys.each { |key| root.delete(YAML::Any.new(key)) }
        end
      rescue YAML::ParseException | JSON::ParseException
        # The normal parser reports errors using the actual rendered source.
        source
      end

      private def apply_rule(config, rule, path, relative, language, source, raw_fields, prompt) : String
        fields = rule.fields.to_h { |field| {field.name, field} }
        declared = Content::FrontMatterSchema.declared_keys(config)
        taxonomies = Content::FrontMatterSchema.taxonomy_names(config)
        taxonomy_set = taxonomies.to_set
        extra = Processor::Markdown.parse(source, path, declared, taxonomy_set)[:extra]
        cascade = inherited_cascade(config, relative, language, declared, taxonomy_set)

        edits = {} of Models::ContentSchemaField => Models::SchemaValue
        raw_fields.each do |key, raw|
          field = fields[key]? || raise field_error("#{path}: field #{key.inspect} is not declared in the matching content schema.")
          value, problem = parse_field(field, raw)
          raise field_error("#{path}: field #{key.inspect}: #{problem}") if value.nil?
          edits[field] = value
        end

        if edits.empty?
          candidate = source
        else
          candidate = write_fields(source, edits, config, path, taxonomy_set)
          extra = Processor::Markdown.parse(candidate, path, declared, taxonomy_set)[:extra]
        end
        author_ids = Content::FrontMatterSchema.author_ids([rule]) { Core::Build::DataDisk.load_hash["authors"]? }
        result = Content::FrontMatterSchema.check(rule, path, candidate, extra, cascade, taxonomies: taxonomies, author_ids: author_ids)
        Content::FrontMatterSchema.raise_if_any!(result.violations, FIELD_HINT) unless prompt
        missing, invalid = result.violations.partition { |issue| issue.message == Content::FrontMatterSchema::MISSING_REQUIRED }
        Content::FrontMatterSchema.raise_if_any!(invalid, FIELD_HINT)

        additions = {} of Models::ContentSchemaField => Models::SchemaValue
        result.defaults.each { |key, value| additions[fields[key]] = value }
        if prompt
          missing.each do |issue|
            field = fields[issue.field]
            loop do
              raw = prompt.call(field) || raise Cancelled.new
              value, problem = parse_field(field, raw)
              unless value.nil?
                additions[field] = value
                break
              end
              Logger.warn "#{field.name}: #{problem}"
            end
          end
        end

        return candidate if additions.empty?
        edits.merge!(additions)
        output = write_fields(source, edits, config, path, taxonomy_set)
        extra = Processor::Markdown.parse(output, path, declared, taxonomy_set)[:extra]
        result = Content::FrontMatterSchema.check(rule, path, output, extra, cascade, taxonomies: taxonomies, author_ids: author_ids)
        Content::FrontMatterSchema.raise_if_any!(result.violations, FIELD_HINT)
        output
      end

      private def parse_field(field : Models::ContentSchemaField, raw : String) : {Models::SchemaValue?, String?}
        return {nil, "expected UTF-8 text"} unless raw.valid_encoding?
        value = case field.type
                when "string", "date" then raw
                when "bool"           then {"true" => true, "false" => false}[raw]?
                when "int"            then raw.to_i64?
                when "float"          then raw.to_f64?.try { |number| number if number.finite? }
                when "array", "table"
                  input = JSON.parse(raw)
                  if field.references && (terms = input.as_a?)
                    if problem = Models::ContentSchemaField.author_input_problem(terms)
                      return {nil, problem}
                    end
                    Processor::Markdown.taxonomy_terms(terms, "authors")
                  elsif input.as_a? || input.as_h?
                    Processor::Markdown.extra_value(input)
                  end
                end
        return {nil, "expected #{field.type}, got #{raw.inspect}"} if value.nil?
        if problem = field.problem(value)
          return {nil, problem}
        end
        {value, nil}
      rescue JSON::ParseException
        {nil, "expected #{field.type}, got #{raw.inspect}"}
      end

      private def write_fields(source, edits, config, path, taxonomy_names) : String
        edit_front_matter(source, path, default_dialect(config)) do |root|
          edits.each { |field, value| set_field(root, field, value, path, taxonomy_names) }
        end
      end

      private def edit_front_matter(source : String, path : String, fallback : Symbol, & : Hash(YAML::Any, YAML::Any) ->) : String
        clean = Utils::TextUtils.strip_bom(source)
        bom = source.starts_with?('\uFEFF') ? "\uFEFF" : ""
        scanner = Utils::FrontmatterScanner
        detected = scanner.detect(clean)
        detected = nil if detected && detected[0] == :yaml && !scanner.yaml_front_matter?(detected[1])
        dialect, block = detected || {fallback, ""}
        body = detected ? body_after_front_matter(clean, dialect) : clean
        document = case dialect
                   when :toml then Utils::FrontmatterWriter.toml_to_yaml_any(TOML::Any.new(TOML.parse_for_frontmatter_edit(block)), preserve_times: true)
                   when :json then YAML.parse(block.empty? ? "{}" : JSON.parse(block).to_yaml)
                   else            YAML.parse_for_frontmatter_edit(block)
                   end
        root = document.as_h? || {} of YAML::Any => YAML::Any
        yield root
        document = YAML::Any.new(root)
        bom + case dialect
        when :toml then "+++\n#{Utils::FrontmatterWriter::TomlBuilder.new(preserve_times: true).build_inline(document)}+++\n#{body}"
        when :json then "#{document.to_json}\n#{body}"
        else
          front = root.empty? ? "---\n" : serialize_yaml(document)
          "#{front}---\n#{body}"
        end
      rescue ex : JSON::Error
        raise field_error("#{path}: cannot write JSON front matter: #{ex.message}")
      end

      private def serialize_yaml(document : YAML::Any) : String
        nodes = YAML::Nodes::Builder.new
        emit_yaml(document, nodes)
        YAML.build { |builder| nodes.document.to_yaml(builder) }
      end

      private def emit_yaml(value : YAML::Any, nodes : YAML::Nodes::Builder) : Nil
        case raw = value.raw
        when Time
          # Time#to_yaml compresses any midnight to a date, losing its offset.
          nodes.scalar(Utils::FrontmatterWriter.serialize_edited_time(raw))
        when Hash
          nodes.mapping(reference: raw) do
            raw.each do |key, entry|
              emit_yaml(key, nodes)
              emit_yaml(entry, nodes)
            end
          end
        when Array
          nodes.sequence(reference: raw) { raw.each { |entry| emit_yaml(entry, nodes) } }
        else
          raw.to_yaml(nodes)
        end
      end

      private def default_dialect(config : Models::Config) : Symbol
        return :yaml if config.content_new.yaml?
        return :json if config.content_new.json?
        :toml
      end

      private def body_after_front_matter(source : String, dialect : Symbol) : String
        scanner = Utils::FrontmatterScanner
        if dialect == :json
          scanner.json_body(scanner.strip_frontmatter(source))
        else
          fence = dialect == :toml ? /^(?:\+\+\+)[ \t]*\r?$/m : /^---[ \t]*\r?$/m
          opening_end = source.index!('\n') + 1
          closing = source.match!(fence, opening_end)
          closing.post_match.lchop('\n')
        end
      end

      private def set_field(root, field, value, path, taxonomy_names) : Nil
        name = field.extra_key || field.name
        key = YAML::Any.new(name)
        encoded = if value.is_a?(Time)
                    YAML::Any.new(Utils::FrontmatterWriter.serialize_edited_time(value))
                  else
                    YAML.parse(value.to_yaml)
                  end
        extra_key = YAML::Any.new("extra")
        extra = root[extra_key]?.try(&.as_h?)
        if field.extra_key
          if extra.nil?
            if current = root[extra_key]?
              raise field_error("#{path}: 'extra' must be a table to set #{field.name.inspect}.") unless current.raw.nil?
            end
          end
          # An archetype's YAML aliases may share this mapping elsewhere.
          updated = extra.try(&.dup) || {} of YAML::Any => YAML::Any
          updated[key] = encoded
          root[extra_key] = YAML::Any.new(updated)
          root[key] = encoded if root.has_key?(key) && !Content::FrontMatterSchema::KNOWN_KEYS.includes?(name)
        elsif !Content::FrontMatterSchema::KNOWN_KEYS.includes?(name) && extra && extra.has_key?(key)
          updated = extra.dup
          updated[key] = encoded
          root[extra_key] = YAML::Any.new(updated)
          root[key] = encoded if root.has_key?(key)
        else
          root[key] = encoded
        end

        # Nested taxonomy arrays win over bare arrays for categories even
        # when the site doesn't generate category pages.
        if field.extra_key.nil? && field.type == "array" && (name == "categories" || taxonomy_names.includes?(name))
          taxonomy_key = YAML::Any.new("taxonomies")
          if (taxonomies = root[taxonomy_key]?.try(&.as_h?)) && taxonomies.has_key?(key)
            updated = taxonomies.dup
            updated[key] = encoded
            root[taxonomy_key] = YAML::Any.new(updated)
          end
        end
      end

      private def inherited_cascade(config, relative, language, declared, taxonomies) : Hash(String, Models::ExtraValue)
        sections = [] of Models::Section
        page = Models::Page.new(relative)
        page.language = language unless language == config.default_language
        stems = if page.language
                  ["_index.#{page.language}"]
                elsif config.multilingual?
                  ["_index", "_index.#{config.default_language}"]
                else
                  ["_index"]
                end

        directory = File.dirname(relative)
        loop do
          # Like the build's content walk, skip directory symlinks and
          # consult only regular, publishable section source files.
          parent = File.join("content", directory)
          unless Path[directory].parts.accumulate("content") { |prefix, part| File.join(prefix, part) }.any? { |part| File.symlink?(part) }
            stems.each do |stem|
              Core::Build::Phases::ReadContent::PAGE_EXTENSIONS.each do |extension|
                file = File.join(directory, stem + extension).lchop("./")
                path = File.join(parent, stem + extension)
                next if config.content_files.ignored?(file)
                next unless Utils::PathUtils.publishable_project_source?(path, Dir.current)
                next unless File.info?(path).try(&.file?)
                section = Models::Section.new(file)
                section.language = page.language
                section.cascade = Processor::Markdown.parse(File.read(path), path, declared, taxonomies)[:cascade]
                sections << section
              end
            end
          end
          break if directory == "."
          directory = File.dirname(directory)
        end
        builder = Core::Build::Builder.new
        builder.merged_cascade_for(page, builder.build_cascade_map(sections.sort_by!(&.path)))
      end

      private def field_error(message : String) : HwaroError
        HwaroError.new(code: Errors::HWARO_E_CONTENT, message: message, hint: FIELD_HINT)
      end
    end
  end
end

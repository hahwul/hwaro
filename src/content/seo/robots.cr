require "uri"
require "../../models/config"
require "../../utils/logger"

module Hwaro
  module Content
    module Seo
      class Robots
        def self.generate(config : Models::Config, output_dir : String, verbose : Bool = false)
          return unless config.robots.enabled

          content = String.build do |str|
            # Add rules
            config.robots.rules.each do |rule|
              str << "User-agent: #{rule.user_agent.gsub('\n', ' ')}\n"

              unless rule.content_signal.empty?
                str << "Content-Signal: "
                rule.content_signal.join(str, ", ") { |(name, value), io| io << name << '=' << (value ? "yes" : "no") }
                str << '\n'
              end

              rule.allow.each do |path|
                str << "Allow: #{path.gsub('\n', ' ')}\n"
              end

              rule.disallow.each do |path|
                str << "Disallow: #{path.gsub('\n', ' ')}\n"
              end

              # When both allow and disallow are empty, explicitly allow all
              if rule.allow.empty? && rule.disallow.empty?
                str << "Allow: /\n"
              end

              str << "\n"
            end

            # Default rule if no rules provided
            if config.robots.rules.empty?
              str << "User-agent: *\n"
              str << "Allow: /\n"
              str << "\n"
            end

            # Add Sitemap directive if sitemap is enabled and base_url is set
            if config.sitemap.enabled && !config.base_url.empty?
              base_url = config.base_url.rstrip('/')
              # `File.basename`, matching where Sitemap.generate actually writes
              # the file: it basenames the configured filename so the output
              # can't escape the public tree. Advertising the raw config value
              # here pointed robots.txt at `/reports/sitemap.xml` while the
              # file sat at `/sitemap.xml` — a 404 for every crawler that
              # followed it.
              sitemap_filename = URI.encode_path_segment(File.basename(config.sitemap.filename))
              sitemap_url = "#{base_url}/#{sitemap_filename}"
              str << "Sitemap: #{sitemap_url}\n"
            end
          end

          filename = File.basename(config.robots.filename)
          file_path = File.join(output_dir, filename)
          Hwaro::Utils::FileSafe.atomic_write(file_path, content)
          Logger.action :create, file_path if verbose
          Logger.info "  Generated robots.txt" if verbose
        end
      end
    end
  end
end

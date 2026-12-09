module Hwaro
  module Services
    class Deployer
      private def deploy_build_dir(target : Models::DeploymentTarget, effective : EffectiveOptions) : String?
        build = target.build.nil? ? effective.config.deployment.build : target.build
        return unless build
        return unless dir = effective.build_dir
        if dir.blank?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG, message: "[build] output_dir must not be empty.")
        end
        expand_local_path(dir)
      end

      private def build_deploy_site(source_dir : String, effective : EffectiveOptions) : Nil
        return if effective.built
        if error = effective.build_error
          raise error
        end

        begin
          options = Config::Options::BuildOptions.new(output_dir: source_dir, env: effective.env)
          options.output_dir_explicit = true
          builder = Core::Build::Builder.new
          Content::Hooks.all.each { |hook| builder.register(hook) }
          unless builder.run(options, config: effective.config)
            raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_INTERNAL, message: "Build failed before deployment.")
          end
          effective.built = true
        rescue ex
          effective.build_error = ex
          raise ex
        end
      end

      # Validate the target before running build hooks or writing output.
      # Arbitrary user commands have no statically known dependencies.
      private def preflight_destination!(target : Models::DeploymentTarget, source_dir : String, *, check_tools : Bool) : String
        if command = target.command
          expand_placeholders(command, source_dir, target)
          return target.url.presence || "(custom command)"
        end

        url = target.url
        raise_missing_url!(target) if url.empty?
        if destination = local_directory_destination(url)
          directory = expand_local_path(destination)
          classify_io_errors(target) do
            check_overlap!(source_dir, directory)
            require_directory_destination!(target, directory)
          end
          return directory
        end

        command = auto_command_for_url(url, source_dir) || raise_unsupported_scheme!(target, url)
        executable = command.split(' ', 2).first
        if check_tools && !deploy_tool_available?(executable)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "Deploy target '#{target.name}' requires '#{executable}' on PATH.",
            hint: "Install the provider CLI and configure its credentials, then run hwaro deploy again.",
          )
        end
        url
      end

      private def deploy_tool_available?(name : String) : Bool
        {% if flag?(:windows) %}
          # Provider syncs run under cmd.exe, which also resolves .cmd and
          # .bat launchers (for example, Azure CLI and the Google Cloud SDK).
          extensions = ENV["PATHEXT"]?.presence || ".COM;.EXE;.BAT;.CMD"
          extensions.split(';', remove_empty: true).any? { |ext| Process.find_executable(name + ext) }
        {% else %}
          !!Process.find_executable(name)
        {% end %}
      end

      private def build_publish_plan(target : Models::DeploymentTarget, build_dir : String, destination : String,
                                     publish : String = "Publish the built site") : Array(PlannedOp)
        [
          PlannedOp.new(target.name, "build", "Build site", nil, build_dir),
          PlannedOp.new(target.name, "publish", publish, build_dir, destination),
        ]
      end

      private def log_deploy_plan(target : Models::DeploymentTarget, ops : Array(PlannedOp)) : Nil
        Logger.result do
          Logger.section("dry run · #{target.name}")
          ops.each { |op| Logger.item("#{op.path} → #{op.destination}") }
        end
      end
    end
  end
end

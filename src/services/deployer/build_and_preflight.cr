module Hwaro
  module Services
    class Deployer
      private record PreflightTarget,
        destination : String,
        command : String? = nil,
        expanded_command : String? = nil,
        custom_command : Bool = false

      private def configured_deploy_build_dir(target : Models::DeploymentTarget, effective : EffectiveOptions) : String?
        build = target.build.nil? ? effective.config.deployment.build : target.build
        effective.build_dir if build
      end

      private def deploy_build_dir(target : Models::DeploymentTarget, effective : EffectiveOptions) : String?
        return unless dir = configured_deploy_build_dir(target, effective)
        if dir.blank?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG, message: "[build] output_dir must not be empty.")
        end
        effective.config.require_resolved_base_url!(nil)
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
      private def preflight_destination!(
        target : Models::DeploymentTarget,
        source_dir : String,
        *,
        check_tools : Bool,
      ) : PreflightTarget
        if command = target.command
          expanded = expand_placeholders(command, source_dir, target)
          destination = Utils::TextUtils.hide_userinfo(target.url).presence || "(custom command)"
          return PreflightTarget.new(destination, command, expanded, custom_command: true)
        end

        url = target.url
        raise_missing_url!(target) if url.blank?
        if destination = local_directory_destination(url)
          validate_target_globs!(target)
          directory = expand_local_path(destination)
          classify_io_errors(target) do
            check_overlap!(source_dir, directory)
            require_directory_destination!(target, directory)
          end
          return PreflightTarget.new(directory)
        end

        command = auto_command_for_url(url, source_dir) || raise_unsupported_scheme!(target, url)
        expanded = expand_placeholders(command, source_dir, target)
        executable = command.split(' ', 2).first
        if check_tools && !deploy_tool_available?(executable)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "Deploy target '#{target.name}' requires '#{executable}' on PATH.",
            hint: "Install the provider CLI and configure its credentials, then run hwaro deploy again.",
          )
        end
        PreflightTarget.new(Utils::TextUtils.hide_userinfo(url), command, expanded)
      end

      private def warn_preflight_target(
        target : Models::DeploymentTarget,
        preflight : PreflightTarget,
        deployment : Models::DeploymentConfig,
      ) : Nil
        if preflight.custom_command
          warn_unapplied_target_options(target)
          warn_unapplied_matchers(target, deployment)
        elsif preflight.command
          warn_unapplied_target_options(target)
        else
          warn_local_header_matchers(target, deployment)
        end
      end

      private def preflight_publish_description(preflight : PreflightTarget) : String
        if expanded = preflight.expanded_command
          "Run command: #{Utils::TextUtils.hide_userinfo(expanded)}"
        else
          "Publish the built site"
        end
      end

      # Confirm before running a shared build when `--confirm` is active or a
      # command target carries shell metacharacters. Returns `{proceed, confirmed}`
      # where `confirmed` is true iff the user approved this target here.
      private def pre_build_confirmation(
        target : Models::DeploymentTarget,
        preflight : PreflightTarget,
        source_dir : String,
        effective : EffectiveOptions,
      ) : {Bool, Bool}
        cmd = preflight.command
        expanded = preflight.expanded_command
        risky = !effective.force && cmd && expanded && risky_deploy_command?(cmd, expanded, source_dir, target)
        return {true, false} unless effective.confirm || risky

        Logger.info "  Command: #{Utils::TextUtils.hide_userinfo(expanded)}" if expanded
        if risky
          Logger.warn "Deploy command contains shell metacharacters (pipes, redirects, subshells, etc.)."
        end
        prompt = if preflight.custom_command
                   "Build and run deploy command for '#{target.name}'?"
                 else
                   "Build and deploy '#{target.name}' to #{preflight.destination}?"
                 end
        if confirm?(prompt)
          {true, true}
        else
          Logger.warn "Cancelled."
          {false, false}
        end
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

      private def build_publish_plan(
        target : Models::DeploymentTarget,
        build_dir : String,
        destination : String,
        publish : String = "Publish the built site",
        *,
        include_build : Bool = true,
      ) : Array(PlannedOp)
        ops = [] of PlannedOp
        ops << PlannedOp.new(target.name, "build", "Build site", nil, build_dir) if include_build
        ops << PlannedOp.new(target.name, "publish", publish, build_dir, destination)
        ops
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

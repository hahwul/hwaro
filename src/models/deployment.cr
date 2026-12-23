require "toml"

module Hwaro
  module Models
    class DeploymentMatcher
      property pattern : String
      property cache_control : String?
      property content_type : String?
      # nil = unset; an explicit `false` still claims the file, so an
      # earlier matcher can opt a path out of a later `gzip = true` one.
      property gzip : Bool?
      property force : Bool

      def initialize
        @pattern = ""
        @cache_control = nil
        @content_type = nil
        @gzip = nil
        @force = false
      end
    end

    record GitBranchTarget, type : String, remote : String, branch : String do
      def github_pages? : Bool
        type == "github-pages"
      end

      def label : String
        github_pages? ? "GitHub Pages" : "Codeberg Pages"
      end

      def ref : String
        "refs/heads/#{branch}"
      end

      # For messages and plans: a token in the remote's URL stays out.
      def destination : String
        "#{Utils::TextUtils.hide_userinfo(remote)}:#{ref}"
      end
    end

    class DeploymentTarget
      property name : String
      property url : String
      property include : String?
      property exclude : String?
      property strip_index_html : Bool
      property command : String?
      property git_branch : GitBranchTarget? = nil
      property build : Bool? = nil

      def initialize
        @name = ""
        @url = ""
        @include = nil
        @exclude = nil
        @strip_index_html = false
        @command = nil
      end
    end

    class DeploymentConfig
      # Parsed for forward compatibility but not applied by the built-in
      # sync; `Deployer#warn_unapplied_workers` compares against this to tell
      # an explicit setting apart from the default.
      DEFAULT_WORKERS = 10

      property target : String?
      property build : Bool = false
      property confirm : Bool
      property dry_run : Bool
      property force : Bool
      property max_deletes : Int32
      property workers : Int32
      property source_dir : String
      property targets : Array(DeploymentTarget)
      property matchers : Array(DeploymentMatcher)

      def initialize
        @target = nil
        @confirm = false
        @dry_run = false
        @force = false
        @max_deletes = 256
        @workers = DEFAULT_WORKERS
        @source_dir = "public"
        @targets = [] of DeploymentTarget
        @matchers = [] of DeploymentMatcher
      end

      def target_named(name : String) : DeploymentTarget?
        @targets.find { |t| t.name == name }
      end
    end
  end
end

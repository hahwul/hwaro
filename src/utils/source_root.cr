require "./errors"
require "./path_utils"

module Hwaro
  module Utils
    # `content/` and `static/` are published whole. A repository can carry
    # either one as a link, and followed it would publish, rewrite or delete a
    # directory of the machine that builds. The files below it are checked one
    # by one; this checks the directory they are read through.
    module SourceRoot
      extend self

      # The directories a build publishes from.
      PUBLISHED = {"content", "static"}

      # True when `dir` is reached through a link that leaves the project (or
      # enters `.git/`, `.hwaro/`). False for a directory that does not exist:
      # a command reports that in its own words.
      def leads_out?(dir : String) : Bool
        real = File.realpath(dir)
        !PathUtils.publishable_project_path?(real, File.realpath(anchor(dir)))
      rescue File::Error
        false
      end

      def guard!(dir : String) : Nil
        return unless leads_out?(dir)
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: message(dir),
          hint: "Move the files into the project (a Git submodule works too), or remove the link.",
        )
      end

      # Both published directories of the project in the current directory.
      def guard_project! : Nil
        PUBLISHED.each { |dir| guard!(dir) }
      end

      def message(dir : String) : String
        "#{dir} is a link to a directory outside the project or to a protected one (.git, .hwaro)"
      end

      # What `dir` has to stay inside. A path that starts elsewhere (`-c
      # ../site/content`) names its own place, so only its last step is
      # checked: against the directory that holds it.
      private def anchor(dir : String) : String
        return File.dirname(PathUtils.chomp_separator(dir)) if PathUtils.absolute?(dir) || PathUtils.escapes_parent?(dir)
        Dir.current
      end
    end
  end
end

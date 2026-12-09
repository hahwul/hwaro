require "../utils/errors"
require "../utils/frontmatter_writer"

module Hwaro
  module Services
    # The GitHub Actions workflow written by `hwaro tool platform github-pages`.
    module GithubActionsWorkflow
      def self.validate_workflow_output_dir!(output_dir : String) : Nil
        if output_dir.includes?("${{") || output_dir.each_char.any?(&.control?)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "[build] output_dir #{output_dir.inspect} cannot be used in a CI workflow.",
            hint: "Remove Actions expression markers ('${{') and control characters from [build] output_dir.",
          )
        end
      end

      def self.content(output_dir : String = "public") : String
        validate_workflow_output_dir!(output_dir)
        artifact_path = Utils::FrontmatterWriter.yaml_scalar(output_dir)
        <<-YAML
          ---
          name: Deploy Hwaro to GitHub Pages

          on:
            push:
              branches: ["**"]
            pull_request:
            workflow_dispatch:

          permissions:
            contents: read

          concurrency:
            group: pages-${{ github.ref }}
            cancel-in-progress: false

          jobs:
            build:
              if: github.event_name == 'pull_request' || (github.ref_type == 'branch' && github.ref_name == github.event.repository.default_branch)
              runs-on: ubuntu-latest
              steps:
                - name: Checkout
                  uses: actions/checkout@v6
                  with:
                    persist-credentials: false

                - name: Build site
                  uses: hahwul/hwaro@v#{Hwaro.release_channel}
                  with:
                    build_only: true
                    output_dir: #{artifact_path}

                - name: Upload Pages artifact
                  if: github.event_name != 'pull_request'
                  uses: actions/upload-pages-artifact@v5
                  with:
                    path: #{artifact_path}
                    include-hidden-files: true

            deploy:
              if: github.event_name != 'pull_request' && github.ref_type == 'branch' && github.ref_name == github.event.repository.default_branch
              needs: build
              runs-on: ubuntu-latest
              permissions:
                pages: write
                id-token: write
              environment:
                name: github-pages
                url: ${{ steps.deployment.outputs.page_url }}
              steps:
                - name: Deploy to GitHub Pages
                  id: deployment
                  uses: actions/deploy-pages@v5

          YAML
      end
    end
  end
end

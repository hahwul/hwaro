require "../../../spec_helper"
require "../../../../src/services/importers/obsidian_importer"

describe Hwaro::Services::Importers::ObsidianImporter do
  describe "#run" do
    it "ignores an unfilled template placeholder title and falls back to the file name" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "daily.md"), "---\ntitle: {{title}}\n---\nTemplate body\n")

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::ObsidianImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian", path: dir, output_dir: output_dir))

        file = Dir.glob(File.join(output_dir, "**", "daily.md")).first
        File.read(file).should contain(%(title = "daily"))
      end
    end

    it "imports a basic Obsidian note with YAML frontmatter" do
      Dir.mktmpdir do |dir|
        post_content = <<-OBSIDIAN
          ---
          title: "My Note"
          date: 2024-06-01
          tags:
            - pkm
            - notes
          ---
          This is my Obsidian note.
          OBSIDIAN

        File.write(File.join(dir, "my-note.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        result = importer.run(options)

        result.success.should be_true
        result.imported_count.should eq(1)

        output_file = File.join(output_dir, "posts", "my-note.md")
        File.exists?(output_file).should be_true

        content = File.read(output_file)
        content.should contain("+++")
        content.should contain("title = \"My Note\"")
        content.should contain("tags = [\"pkm\", \"notes\"]")
      end
    end

    it "flattens nested YAML array tags (tags: [[a, b]])" do
      Dir.mktmpdir do |dir|
        # Obsidian users (via plugins or shorthand) can write nested arrays
        # for tags. Previously the inner array was stringified to a JSON
        # literal ('["a", "b"]') and landed as a single bogus tag.
        post_content = <<-OBSIDIAN
          ---
          title: "Nested Tags"
          tags: [[misc, research], [project/alpha]]
          aliases: [[alt-name, other-name]]
          ---
          Body.
          OBSIDIAN

        File.write(File.join(dir, "nested.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)

        content = File.read(File.join(output_dir, "posts", "nested-tags.md"))
        content.should contain(%(tags = ["misc", "research", "project/alpha"]))
        content.should contain(%(aliases = ["alt-name", "other-name"]))
        # Guard against the previous bug form: a tag value of `["misc"]`
        # (stringified JSON), which serializes to the escaped quote below.
        content.should_not contain(%q(\"misc))
      end
    end

    it "converts wiki-links to absolute site URLs when the target exists in the vault" do
      # `[[Other Page]]` used to produce `[Other Page](other-page)`, which the
      # browser resolved relative to the *current* page (e.g.
      # `/posts/wiki-links/other-page`) — guaranteed 404 because the actual
      # target lives at `/posts/other-page/`. The importer now pre-scans the
      # whole vault and emits absolute paths instead.
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "wiki-links.md"), <<-OBSIDIAN)
          ---
          title: "Wiki Links"
          ---
          See [[Other Page]] for details.
          Also check [[Long Page Name|short name]].
          Anchor: [[Long Page Name#Subsection]].
          Unknown target: [[Ghost]].
          OBSIDIAN
        File.write(File.join(dir, "other-page.md"), <<-OBSIDIAN)
          ---
          title: "Other Page"
          ---
          Body.
          OBSIDIAN
        File.write(File.join(dir, "long-page-name.md"), <<-OBSIDIAN)
          ---
          title: "Long Page Name"
          ---
          ## Subsection
          Body.
          OBSIDIAN

        output_dir = File.join(dir, "output")
        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        ))

        content = File.read(File.join(output_dir, "posts", "wiki-links.md"))
        content.should contain("[Other Page](/posts/other-page/)")
        content.should contain("[short name](/posts/long-page-name/)")
        # Anchor should survive — the inline-tag stripper previously ate it.
        content.should contain("[Long Page Name#Subsection](/posts/long-page-name/#subsection)")
        # Unknown targets fall back to a slug rather than dropping the link,
        # so the author still has *something* to fix up manually.
        content.should contain("[Ghost](ghost)")
      end
    end

    it "resolves folder wiki-links relative to the note and by partial path" do
      Dir.mktmpdir do |dir|
        Dir.mkdir_p(File.join(dir, "Notes", "Sub"))
        Dir.mkdir_p(File.join(dir, "Other"))
        File.write(File.join(dir, "Notes", "Alpha.md"),
          "[[Sub/Gamma|the gamma]] and [[../Other/Delta]] and [[Notes/Sub/Gamma#Part]]\n")
        File.write(File.join(dir, "Other", "Beta.md"), "[[Sub/Gamma]]\n")
        File.write(File.join(dir, "Other", "Delta.md"), "delta\n")
        File.write(File.join(dir, "Notes", "Sub", "Gamma.md"), "gamma\n")

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::ObsidianImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        ))

        alpha = File.read(File.join(output_dir, "notes", "alpha.md"))
        alpha.should contain("[the gamma](/notes/sub/gamma/)")
        alpha.should contain("[../Other/Delta](/other/delta/)")
        alpha.should contain("[Notes/Sub/Gamma#Part](/notes/sub/gamma/#part)")
        File.read(File.join(output_dir, "other", "beta.md")).should contain("[Sub/Gamma](/notes/sub/gamma/)")
      end
    end

    it "prefers actual note paths over colliding filenames and aliases" do
      Dir.mktmpdir do |dir|
        Dir.mkdir_p(File.join(dir, "Books"))
        Dir.mkdir_p(File.join(dir, "Team"))
        File.write(File.join(dir, "Books", "Plan.md"), "---\ntitle: Roadmap\n---\nBooks plan.\n")
        File.write(File.join(dir, "Team", "Plan.md"), "Team plan.\n")
        File.write(File.join(dir, "zz-alias.md"), "---\naliases: [Books/Plan, Old Name]\n---\nAnother note.\n")
        File.write(File.join(dir, "Books", "Reader.md"), <<-OBSIDIAN)
          [[Plan|local]] [[Books/Plan|qualified]] [[./Plan|relative]]
          [[../Team/Plan|cross-folder]] [[Old Name|alias]]
          OBSIDIAN

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::ObsidianImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        ))

        content = File.read(File.join(output_dir, "books", "reader.md"))
        content.should contain("[local](/books/roadmap/)")
        content.should contain("[qualified](/books/roadmap/)")
        content.should contain("[relative](/books/roadmap/)")
        content.should contain("[cross-folder](/team/plan/)")
        content.should contain("[alias](/posts/zz-alias/)")
      end
    end

    it "resolves wiki-links via the front-matter `aliases:` list" do
      # Obsidian's killer feature for wiki-links is renaming a note without
      # breaking inbound links — the alias list keeps the old names valid.
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "linker.md"), <<-OBSIDIAN)
          ---
          title: "Linker"
          ---
          Follow [[Old Name]] please.
          OBSIDIAN
        File.write(File.join(dir, "new-page.md"), <<-OBSIDIAN)
          ---
          title: "New Page"
          aliases:
            - Old Name
          ---
          Body.
          OBSIDIAN

        output_dir = File.join(dir, "output")
        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        ))

        content = File.read(File.join(output_dir, "posts", "linker.md"))
        content.should contain("[Old Name](/posts/new-page/)")
      end
    end

    it "converts image embeds to standard markdown" do
      Dir.mktmpdir do |dir|
        post_content = <<-OBSIDIAN
          ---
          title: "Embeds"
          ---
          Here is an image: ![[photo.png]]
          OBSIDIAN

        File.write(File.join(dir, "embeds.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "embeds.md"))
        content.should contain("![photo.png](photo.png)")
      end
    end

    # Obsidian names pasted images `Pasted image <timestamp>.png`; a space
    # ends a bare Markdown destination, so the embed rendered as text.
    it "wraps an image embed target holding a space or paren in <…>" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "embeds.md"), "---\ntitle: \"Embeds\"\n---\n![[Pasted image 2024.png]] and ![[shot (1).png]] and ![[photo.png]]\n")
        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(source_type: "obsidian", path: dir, output_dir: output_dir)
        Hwaro::Services::Importers::ObsidianImporter.new.run(options)

        content = File.read(File.join(output_dir, "posts", "embeds.md"))
        content.should contain("![Pasted image 2024.png](<Pasted image 2024.png>)")
        content.should contain("![shot (1).png](<shot (1).png>)")
        content.should contain("![photo.png](photo.png)")
      end
    end

    it "skips hidden directories like .obsidian" do
      Dir.mktmpdir do |dir|
        obsidian_dir = File.join(dir, ".obsidian")
        FileUtils.mkdir_p(obsidian_dir)

        File.write(File.join(dir, "real-note.md"), "# Real Note\nContent.")
        File.write(File.join(obsidian_dir, "config.md"), "# Config\nNot a note.")

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)
      end
    end

    it "skips drafts when options.drafts is false" do
      Dir.mktmpdir do |dir|
        post_content = <<-OBSIDIAN
          ---
          title: "Draft Note"
          draft: true
          ---
          Draft content.
          OBSIDIAN

        File.write(File.join(dir, "draft-note.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
          drafts: false,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        result = importer.run(options)

        result.imported_count.should eq(0)
        result.skipped_count.should eq(1)
      end
    end

    it "imports drafts when options.drafts is true" do
      Dir.mktmpdir do |dir|
        post_content = <<-OBSIDIAN
          ---
          title: "Draft Note"
          draft: true
          ---
          Draft content.
          OBSIDIAN

        File.write(File.join(dir, "draft-note.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
          drafts: true,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)

        content = File.read(File.join(output_dir, "posts", "draft-note.md"))
        content.should contain("draft = true")
      end
    end

    it "treats publish: false like a draft" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "Private.md"), "---\npublish: false\n---\nSecret.\n")
        File.write(File.join(dir, "Text.md"), "---\npublish: \"False\"\n---\nSecret.\n")
        File.write(File.join(dir, "Public.md"), "---\npublish: true\n---\nSee [[Private]].\n")
        File.write(File.join(dir, "Plain.md"), "Plain.\n")
        import = ->(drafts : Bool) do
          output_dir = File.join(dir, "output-#{drafts}")
          options = Hwaro::Config::Options::ImportOptions.new(source_type: "obsidian", path: dir, output_dir: output_dir, drafts: drafts)
          Hwaro::Services::Importers::ObsidianImporter.new.run(options)
          Dir.glob(File.join(output_dir, "**", "*.md")).to_h { |path| {File.basename(path), File.read(path)} }
        end

        notes = import.call(false)
        notes.keys.sort!.should eq(["plain.md", "public.md"])
        notes.values.none?(&.includes?("Secret")).should be_true
        notes["public.md"].should_not contain("draft")

        notes = import.call(true)
        notes["private.md"].should contain("draft = true")
        notes["text.md"].should contain("draft = true")
        notes["public.md"].should_not contain("draft")
      end
    end

    it "preserves vault folder structure as sections" do
      Dir.mktmpdir do |dir|
        subdir = File.join(dir, "projects")
        FileUtils.mkdir_p(subdir)

        File.write(File.join(subdir, "my-project.md"), <<-OBSIDIAN
          ---
          title: "My Project"
          ---
          Project notes.
          OBSIDIAN
        )

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(options)

        File.exists?(File.join(output_dir, "projects", "my-project.md")).should be_true
      end
    end

    it "extracts inline tags from body into frontmatter" do
      Dir.mktmpdir do |dir|
        post_content = <<-OBSIDIAN
          ---
          title: "Tagged Note"
          ---
          Some content with #crystal and #programming tags.
          OBSIDIAN

        File.write(File.join(dir, "tagged-note.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "tagged-note.md"))
        content.should contain("tags = [\"crystal\", \"programming\"]")
      end
    end

    it "converts links and embeds in headings while preserving heading text" do
      Dir.mktmpdir do |dir|
        post_content = <<-OBSIDIAN
          ---
          title: "Headings"
          ---
          ## [[Roadmap|Section One]] #topic

          Content with #tag here.

          ### ![[Roadmap|Sub Section]] and `[[Literal]]` ###

          More content.
          OBSIDIAN

        File.write(File.join(dir, "headings.md"), post_content)
        File.write(File.join(dir, "Roadmap.md"), "Roadmap details.\n")

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "headings.md"))
        content.should contain("## [Section One](/posts/roadmap/) #topic\n")
        content.should contain("### [Sub Section](/posts/roadmap/) and `[[Literal]]` ###\n")
        content.should contain(%(tags = ["tag"]))
        content.should contain("Content with  here.")
      end
    end

    it "handles non-image embeds and target note with alt/width option" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "embed-test.md"), <<-OBSIDIAN)
          ---
          title: "Embed Test"
          ---
          Image embed with width: ![[photo.png|400]]
          Note embed: ![[other-page]]
          Note embed with section: ![[other-page#Section]]
          Note embed with alias: ![[other-page|Some Display]]
          OBSIDIAN
        File.write(File.join(dir, "other-page.md"), <<-OBSIDIAN)
          ---
          title: "Other Page"
          ---
          Body.
          OBSIDIAN

        output_dir = File.join(dir, "output")
        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        ))

        content = File.read(File.join(output_dir, "posts", "embed-test.md"))
        # `|400` on an image embed is Obsidian's display width, not an alias,
        # so the filename stays as the alt text.
        content.should contain("Image embed with width: ![photo.png](photo.png)")
        content.should contain("Note embed: [other-page](/posts/other-page/)")
        content.should contain("Note embed with section: [other-page#Section](/posts/other-page/#section)")
        content.should contain("Note embed with alias: [Some Display](/posts/other-page/)")
      end
    end

    it "slugifies section path segments for folders with spaces" do
      Dir.mktmpdir do |dir|
        subdir = File.join(dir, "Daily Notes")
        FileUtils.mkdir_p(subdir)
        File.write(File.join(subdir, "my-note.md"), <<-OBSIDIAN)
          ---
          title: "My Note"
          ---
          See [[Daily Notes/my-note]].
          OBSIDIAN

        output_dir = File.join(dir, "output")
        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        ))

        # Check file was written under slugified section
        output_file = File.join(output_dir, "daily-notes", "my-note.md")
        File.exists?(output_file).should be_true

        # Check URL was resolved correctly via slugified section
        content = File.read(output_file)
        content.should contain("[Daily Notes/my-note](/daily-notes/my-note/)")
      end
    end

    it "ignores embeds, wiki-links, and tags inside fenced code blocks and inline code" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "code-blocks.md"), <<-OBSIDIAN)
          ---
          title: "Code Blocks"
          ---
          ```
          Keep ![[photo.png]] as is.
          Keep [[other-page]] as is.
          Keep #tag as is.
          ```
          Inline `[[other-page]]` and `![[photo.png]]` and `#tag`.
          4-space indented code:
              #tag
              [[other-page]]
          OBSIDIAN

        output_dir = File.join(dir, "output")
        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
        ))

        content = File.read(File.join(output_dir, "posts", "code-blocks.md"))
        content.should contain("Keep ![[photo.png]] as is.")
        content.should contain("Keep [[other-page]] as is.")
        content.should contain("Keep #tag as is.")
        content.should contain("Inline `[[other-page]]` and `![[photo.png]]` and `#tag`.")
        content.should contain("    #tag")
        content.should contain("    [[other-page]]")
      end
    end

    it "resumes Obsidian conversion after a longer closing code fence" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "target.md"), "Target body.\n")
        File.write(File.join(dir, "example.md"), <<-OBSIDIAN)
          ~~~
          Keep [[target]] with #literal.
          ~~~~~

          Visit [[target]] with #example.
          OBSIDIAN

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::ObsidianImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian", path: dir, output_dir: output_dir,
        ))

        content = File.read(File.join(output_dir, "posts", "example.md"))
        content.should contain("Keep [[target]] with #literal.")
        content.should contain("[target](/posts/target/)")
        content.should contain(%(tags = ["example"]))
        content.should_not contain("#example")
      end
    end

    it "excludes drafts from the link map when drafts: false" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "linker.md"), <<-OBSIDIAN)
          ---
          title: "Linker"
          ---
          See [[draft-note]].
          OBSIDIAN
        File.write(File.join(dir, "draft-note.md"), <<-OBSIDIAN)
          ---
          title: "Draft Note"
          draft: true
          ---
          Draft.
          OBSIDIAN

        output_dir = File.join(dir, "output")
        importer = Hwaro::Services::Importers::ObsidianImporter.new
        importer.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "obsidian",
          path: dir,
          output_dir: output_dir,
          drafts: false,
        ))

        content = File.read(File.join(output_dir, "posts", "linker.md"))
        # Since draft-note was skipped, resolving [[draft-note]] should fall back to relative slug, not '/posts/draft-note/'
        content.should contain("[draft-note](draft-note)")
      end
    end

    it "returns error result for non-existent directory" do
      options = Hwaro::Config::Options::ImportOptions.new(
        source_type: "obsidian",
        path: "/non/existent/path",
        output_dir: "/tmp/output",
      )

      importer = Hwaro::Services::Importers::ObsidianImporter.new
      result = importer.run(options)

      result.success.should be_false
      result.message.should contain("not found")
    end
  end
end

describe "Obsidian import: %% comments" do
  it "drops inline and multi-line comments but keeps %% inside code" do
    Dir.mktmpdir do |dir|
      vault = File.join(dir, "vault")
      FileUtils.mkdir_p(vault)
      File.write(File.join(vault, "Note.md"), <<-MD)
        ---
        title: Note
        ---
        Visible start. %%private: call bob%% Still visible.

        %%
        multi-line
        secret #hidden-tag
        %%

        Inline `100%% sure` and:

        ```text
        literal %% kept %%
        ```

        Visible end.
        MD
      output_dir = File.join(dir, "out")
      Hwaro::Services::Importers::ObsidianImporter.new.run(
        Hwaro::Config::Options::ImportOptions.new(source_type: "obsidian", path: vault, output_dir: output_dir))

      content = File.read(File.join(output_dir, "posts", "note.md"))
      content.should_not contain("call bob")
      content.should_not contain("secret")
      content.should_not contain("hidden-tag")
      content.should contain("Visible start.  Still visible.")
      content.should contain("`100%% sure`")
      content.should contain("literal %% kept %%")
      content.should contain("Visible end.")
    end
  end

  it "leaves a note with an unterminated %% untouched" do
    Dir.mktmpdir do |dir|
      vault = File.join(dir, "vault")
      FileUtils.mkdir_p(vault)
      File.write(File.join(vault, "Odd.md"), "---\ntitle: Odd\n---\nA %%b%% c and 50%% more.\n")
      output_dir = File.join(dir, "out")
      Hwaro::Services::Importers::ObsidianImporter.new.run(
        Hwaro::Config::Options::ImportOptions.new(source_type: "obsidian", path: vault, output_dir: output_dir))
      File.read(File.join(output_dir, "posts", "odd.md")).should contain("A %%b%% c and 50%% more.")
    end
  end
end

describe "Obsidian import: hard line breaks" do
  it "keeps the trailing double space of a hard line break" do
    Dir.mktmpdir do |dir|
      vault = File.join(dir, "vault")
      FileUtils.mkdir_p(vault)
      File.write(File.join(vault, "Poem.md"), "---\ntitle: Poem\n---\nRoses are red,  \nviolets are blue. #poetry\n")
      output_dir = File.join(dir, "out")
      Hwaro::Services::Importers::ObsidianImporter.new.run(
        Hwaro::Config::Options::ImportOptions.new(source_type: "obsidian", path: vault, output_dir: output_dir))
      content = File.read(File.join(output_dir, "posts", "poem.md"))
      content.should contain("Roses are red,  \nviolets are blue.\n")
      content.should contain(%(tags = ["poetry"]))
    end
  end
end

describe "Obsidian import: fence opener inside a %% comment" do
  it "keeps stripping comments after a comment that holds a ``` line" do
    Dir.mktmpdir do |dir|
      vault = File.join(dir, "vault")
      FileUtils.mkdir_p(vault)
      File.write(File.join(vault, "Draft.md"), "---\ntitle: Draft\n---\nIntro\n%%\n```\ndraft code\n%%\nAfter %%secret%% end\n")
      output_dir = File.join(dir, "out")
      Hwaro::Services::Importers::ObsidianImporter.new.run(
        Hwaro::Config::Options::ImportOptions.new(source_type: "obsidian", path: vault, output_dir: output_dir))
      content = File.read(File.join(output_dir, "posts", "draft.md"))
      content.should_not contain("draft code")
      content.should_not contain("secret")
      content.should contain("Intro")
      content.should contain("After  end")
    end
  end
end
